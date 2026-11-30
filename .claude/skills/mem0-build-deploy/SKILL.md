---
name: mem0-build-deploy
description: Build mem0's api/dashboard/mcp Docker images and push them to the nca-497-5/ai-memory ECR repo for the dev-silver EKS cluster, then update image digests in the nip-application-deployment values.yaml. Use when building or pushing mem0 server images, deploying to dev-silver/EKS, updating ECR image tags or digests, or hitting arm64/buildx/docker-login problems in this dev environment.
---

# mem0 Build & Deploy (ECR / EKS)

## Critical facts — read before building

- **Target EKS nodes are `linux/arm64` (Graviton)**, not amd64, even though the build host is x86_64. Verify with `kubectl get nodes -o jsonpath='{.items[*].status.nodeInfo.architecture}'`. Always build with `--platform linux/arm64`. Building amd64 by default is the single most likely mistake here.
- ECR registry `230970045646.dkr.ecr.eu-central-1.amazonaws.com`, **one repo** `nca-497-5/ai-memory`, components distinguished by **tag**: `api`, `dashboard`, `mcp` — not separate repos.
- The deployment repo (`~/GIT/nip-application-deployment`) pins images by **digest**, in `deployments/dev-silver/mem0-server/values.yaml`. Every push must be followed by updating the 3 `image.digest` fields there.
- That deployment repo's `develop` branch is ArgoCD auto-synced (`selfHeal`, `prune`) to the live dev-silver cluster. Editing/committing `values.yaml` locally is fine — **never `git push` there without explicit user confirmation.**

## Quick start

```bash
cd /home/myuser/GIT-ai/mem0
.claude/skills/mem0-build-deploy/scripts/build-and-push.sh              # all 3 components
.claude/skills/mem0-build-deploy/scripts/build-and-push.sh api mcp      # just these
.claude/skills/mem0-build-deploy/scripts/build-and-push.sh --skip-values-update   # build+push only
```

The script handles the arm64 platform, the broken docker credential helper, QEMU emulation setup, and pushes two tags per component (`<name>` and `<name>-<git-sha>`). It then **automatically updates the 3 `image.digest` fields** in `deployments/dev-silver/mem0-server/values.yaml` (default path; override with `VALUES_FILE=/path/to/values.yaml`) and prints a `git diff` of the change — it does **not** commit or push that repo.

## Manual workflow (if not using the script)

1. Confirm node architecture (command above) — don't assume amd64.
2. Set up an isolated docker config for this session (default cred helper is broken under WSL) — see REFERENCE.md.
3. Ensure QEMU arm64 emulation: `docker run --rm --platform linux/arm64 alpine true` should print `arm64`/succeed; if not, run `docker run --privileged --rm tonistiigi/binfmt --install arm64`.
4. Per component, `docker buildx build --platform linux/arm64 -f <dockerfile> -t <repo>:<tag> --push <context>` — see REFERENCE.md for exact dockerfile/context per component.
5. Verify: `docker buildx imagetools inspect <repo>:<tag>` and confirm a `Platform: linux/arm64` entry exists.
6. Update the 3 `digest:` lines in `deployments/dev-silver/mem0-server/values.yaml` with the arm64 manifest digests (not the top-level image-index digest). The script does this for you (step 6 in REFERENCE.md's "Updating the deployment repo" explains the mechanics if doing it by hand).

## Known gotchas (full detail in REFERENCE.md)

- **zsh**: `$VAR:tag` is parsed as a history-modifier (`:a` = absolute path, etc.), silently corrupting tags like `$REPO:api`. Always brace it: `${REPO}:api`. This is why the bundled script is real bash, not an inline one-liner.
- `server/Dockerfile.eks` needs `server/.dockerignore` (excludes `dashboard/`) or the API build context balloons to 800MB+.
- `server/dashboard/Dockerfile.eks` must use `pnpm`, not `npm ci` — the real lockfile is `pnpm-lock.yaml` (packageManager field pins pnpm). If dashboard build fails with `npm error EUSAGE` lockfile-mismatch, this fix regressed.
- QEMU-emulated arm64 builds are slow (`next build` ~3.5min vs ~20s native) and unattended waits on this WSL VM can appear to stall — poll every 1–3 min rather than waiting 10+ min blind before assuming a hang.

Full root causes, timing data, and copy-paste commands: [REFERENCE.md](REFERENCE.md)
