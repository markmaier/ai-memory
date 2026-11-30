#!/usr/bin/env bash
# Build and push mem0 api/dashboard/mcp Docker images for the dev-silver EKS
# cluster (arm64/Graviton nodes) to ECR repo nca-497-5/ai-memory, then update
# the pinned digests in the deployment repo's values.yaml.
#
# Usage:
#   build-and-push.sh                        # all 3 components, updates values.yaml
#   build-and-push.sh api mcp                # only these components
#   build-and-push.sh --skip-values-update    # build+push only, don't touch values.yaml
#   VALUES_FILE=/other/path/values.yaml build-and-push.sh   # override values.yaml location
#
# See ../REFERENCE.md for why each step exists (arm64 requirement, docker
# credential workaround, zsh colon-modifier bug, etc).
set -euo pipefail

REGION=eu-central-1
ACCOUNT=230970045646
REPO="${ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com/nca-497-5/ai-memory"
PLATFORM=linux/arm64
VALUES_FILE="${VALUES_FILE:-$HOME/GIT/nip-application-deployment/deployments/dev-silver/mem0-server/values.yaml}"

REPO_ROOT="$(git rev-parse --show-toplevel)"
SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

declare -A DOCKERFILE=(
  [api]="$REPO_ROOT/server/Dockerfile.eks"
  [dashboard]="$REPO_ROOT/server/dashboard/Dockerfile.eks"
  [mcp]="$REPO_ROOT/mcp/Dockerfile"
)
declare -A CONTEXT=(
  [api]="$REPO_ROOT/server"
  [dashboard]="$REPO_ROOT/server/dashboard"
  [mcp]="$REPO_ROOT/mcp"
)

SKIP_VALUES_UPDATE=0
COMPONENTS=()
for arg in "$@"; do
  case "$arg" in
    --skip-values-update) SKIP_VALUES_UPDATE=1 ;;
    *) COMPONENTS+=("$arg") ;;
  esac
done
if [ ${#COMPONENTS[@]} -eq 0 ]; then
  COMPONENTS=(api dashboard mcp)
fi
for c in "${COMPONENTS[@]}"; do
  if [ -z "${DOCKERFILE[$c]:-}" ]; then
    echo "Unknown component: $c (expected: api, dashboard, mcp)" >&2
    exit 1
  fi
done

echo "== checking target node architecture =="
if command -v kubectl >/dev/null 2>&1; then
  ARCHES=$(kubectl get nodes -o jsonpath='{range .items[*]}{.status.nodeInfo.architecture}{"\n"}{end}' 2>/dev/null | sort -u || true)
  if [ -n "$ARCHES" ]; then
    echo "Node architectures seen: $ARCHES"
    if [ "$ARCHES" != "arm64" ]; then
      echo "WARNING: expected only arm64 nodes, saw: $ARCHES — double check before proceeding." >&2
    fi
  else
    echo "kubectl reachable but returned no nodes; assuming arm64 (previously verified for dev-silver)."
  fi
else
  echo "kubectl not available; assuming arm64 (previously verified for dev-silver). Building for $PLATFORM regardless."
fi

echo "== ensuring $PLATFORM emulation is available =="
if ! docker run --rm --platform "$PLATFORM" alpine true >/dev/null 2>&1; then
  echo "Registering QEMU emulation for $PLATFORM..."
  docker run --privileged --rm tonistiigi/binfmt --install arm64
fi

echo "== setting up isolated docker auth (works around broken credential helper) =="
mkdir -p "$SCRATCH/docker-config"
ln -sfn "$HOME/.docker/cli-plugins" "$SCRATCH/docker-config/cli-plugins"
PASS="$(aws ecr get-login-password --region "$REGION")"
AUTH="$(printf 'AWS:%s' "$PASS" | base64 -w0)"
python3 - "$SCRATCH/docker-config/config.json" "$REPO" "$AUTH" <<'PY'
import json, sys
path, repo, auth = sys.argv[1:4]
registry = repo.split("/", 1)[0]
json.dump({"auths": {registry: {"auth": auth}}}, open(path, "w"))
PY
DOCKER_CFG="$SCRATCH/docker-config"

declare -A DIGESTS

for c in "${COMPONENTS[@]}"; do
  df="${DOCKERFILE[$c]}"
  ctx="${CONTEXT[$c]}"
  echo
  echo "== building $c ($PLATFORM) =="
  docker --config "$DOCKER_CFG" buildx build --platform "$PLATFORM" \
    -f "$df" \
    -t "${REPO}:${c}" \
    -t "${REPO}:${c}-${SHA}" \
    --push "$ctx"

  echo "== verifying $c =="
  raw_manifest="$SCRATCH/${c}-manifest.json"
  docker --config "$DOCKER_CFG" buildx imagetools inspect "${REPO}:${c}" --raw > "$raw_manifest"
  digest=$(python3 -c "
import hashlib, json, sys
path = sys.argv[1]
raw = open(path, 'rb').read()
d = json.loads(raw)
# multi-platform push: an image index/manifest-list with a per-arch entry
for m in d.get('manifests', []):
    if m.get('platform', {}).get('architecture') == 'arm64':
        print(m['digest'])
        break
else:
    # single-platform push (buildx 'docker' driver): the tag points straight at
    # one arch-specific image manifest with no 'manifests'/'platform' wrapper —
    # its digest is just the sha256 of the raw manifest bytes.
    print('sha256:' + hashlib.sha256(raw).hexdigest())
" "$raw_manifest")
  if [ -z "$digest" ]; then
    echo "Could not determine an arm64 manifest digest for ${REPO}:${c}" >&2
    exit 1
  fi
  DIGESTS[$c]="$digest"
  echo "$c -> $digest"
done

echo
echo "== digests =="
for c in "${COMPONENTS[@]}"; do
  printf '  %-10s %s\n' "$c" "${DIGESTS[$c]}"
done

if [ "$SKIP_VALUES_UPDATE" -eq 1 ]; then
  echo
  echo "--skip-values-update set: not touching $VALUES_FILE"
  echo "Paste the digests above into the image.digest field for each component."
elif [ ! -f "$VALUES_FILE" ]; then
  echo
  echo "WARNING: values.yaml not found at $VALUES_FILE — skipping auto-update." >&2
  echo "Set VALUES_FILE=/path/to/values.yaml to point at the right file, or paste the digests above manually." >&2
else
  echo
  echo "== updating $VALUES_FILE =="
  for c in "${COMPONENTS[@]}"; do
    python3 - "$VALUES_FILE" "$c" "${DIGESTS[$c]}" <<'PY'
import re, sys
path, component, new_digest = sys.argv[1:4]
text = open(path).read()
pattern = re.compile(rf'(^{component}:\n(?:[ \t].*\n?)*)', re.MULTILINE)
m = pattern.search(text)
if not m:
    print(f"  {component}: ERROR - could not find top-level block '{component}:'", file=sys.stderr)
    sys.exit(1)
block = m.group(1)
new_block, n = re.subn(r'(digest:\s*)sha256:[0-9a-f]{64}', rf'\g<1>{new_digest}', block, count=1)
if n == 0:
    print(f"  {component}: ERROR - no 'digest: sha256:...' line found in this block", file=sys.stderr)
    sys.exit(1)
text = text[:m.start()] + new_block + text[m.end():]
open(path, 'w').write(text)
print(f"  {component}: updated")
PY
  done

  echo
  if git -C "$(dirname "$VALUES_FILE")" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "== diff =="
    git -C "$(dirname "$VALUES_FILE")" --no-pager diff -- "$VALUES_FILE" || true
  fi
fi

echo
echo "Reminder: the deployment repo's develop branch is ArgoCD auto-synced (selfHeal, prune) to the live dev-silver cluster."
echo "Editing/committing values.yaml locally is fine. Do NOT 'git push' there without explicit user confirmation."
