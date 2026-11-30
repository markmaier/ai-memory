# mem0 Build & Deploy — Reference

## Components

| Component | Dockerfile | Build context | ECR tag |
|---|---|---|---|
| api | `server/Dockerfile.eks` | `./server` | `api` |
| dashboard | `server/dashboard/Dockerfile.eks` | `./server/dashboard` | `dashboard` |
| mcp | `mcp/Dockerfile` | `./mcp` | `mcp` |

Registry: `230970045646.dkr.ecr.eu-central-1.amazonaws.com/nca-497-5/ai-memory` (region `eu-central-1`).

## Why arm64

`kubectl get nodes -o jsonpath=...` against the dev-silver cluster returns `arm64` for every node (Graviton instances). A prior session built and pushed `linux/amd64` images by default (matching the x86 build host) — those would have failed to schedule/run correctly on the cluster. Always pass `--platform linux/arm64` to `docker buildx build`. Don't infer target architecture from the build host's architecture.

## Docker auth workaround (this environment)

The default `~/.docker/config.json` has `"credsStore": "wincred.exe"`, a Windows credential helper that fails under WSL interop:

```
error saving credentials - err: exit status 1, out: `The stub received bad data.`
```

This happens even if `--config` points at an empty directory — Docker CLI's plugin discovery (`buildx`) is *also* relative to `--config`, so an isolated config dir with nothing in it loses access to `~/.docker/cli-plugins/` and `buildx` stops being recognized as a subcommand entirely (`docker: unknown command: docker buildx`).

Working approach — isolated config dir, `cli-plugins` symlinked in, credentials written directly (never call `docker login` against this dir; it will still try to invoke a nonexistent credential helper and fail):

```bash
CFG=/path/to/scratch/docker-config
mkdir -p "$CFG"
ln -sfn ~/.docker/cli-plugins "$CFG/cli-plugins"
PASS=$(aws ecr get-login-password --region eu-central-1)
AUTH=$(printf 'AWS:%s' "$PASS" | base64 -w0)
python3 -c "import json; json.dump({'auths': {'230970045646.dkr.ecr.eu-central-1.amazonaws.com': {'auth': '$AUTH'}}}, open('$CFG/config.json','w'))"
docker --config "$CFG" buildx build ...   # pass --config on every subsequent docker/buildx call
```

## QEMU / arm64 emulation

Build host is x86_64. The `default` buildx builder (docker driver) already supports `linux/arm64` once binfmt handlers are registered at the engine level:

```bash
docker run --rm --platform linux/arm64 alpine uname -m   # "exec format error" if not registered
docker run --privileged --rm tonistiigi/binfmt --install arm64
```

No dedicated `buildx create` instance is required. (Pre-existing `arm-builder` / `mem0-builder` instances may show up in `docker buildx ls` from earlier sessions — they're not needed. If you do target one explicitly, `--builder <name>` goes directly after `buildx`, not after `build`: `docker buildx --builder arm-builder build ...`, **not** `docker buildx build --builder arm-builder ...`, which fails with `unknown flag: --builder`.)

## zsh colon-modifier bug

Zsh applies history-style modifiers to bare parameter expansions: `$REPO:api` parses as `$REPO` + modifier `:a` (convert to absolute path) + literal `pi`, producing garbage like `/cwd/path/.../ai-memorypi` — sometimes a hard "invalid reference format" error, sometimes a *silently wrong but valid-looking* tag. Always brace the variable before a literal colon: `${REPO}:api`. The bundled `build-and-push.sh` sidesteps this entirely by being a real bash script (shebang controls the interpreter regardless of the login shell).

## Dockerfile fixes already applied (2026-07-06)

- `server/.dockerignore` — added; excludes `dashboard/`, caches, `.git`, `tests` from the API image's build context (previously `COPY . .` pulled in the whole ~800MB dashboard subtree).
- `server/dashboard/Dockerfile.eks` — switched from `npm ci` (against a stale, untracked `package-lock.json` that didn't match `package.json`) to `pnpm install --frozen-lockfile`, using the project's real tracked `pnpm-lock.yaml` and `packageManager: pnpm@10.34.2` field.

If either regresses, the dashboard build fails fast with an `npm error EUSAGE` lockfile-mismatch — re-apply the same fix (`corepack enable pnpm` + copy `pnpm-lock.yaml`/`pnpm-workspace.yaml` + `pnpm install --frozen-lockfile` / `pnpm run build`).

## Tagging convention

Two tags per component per push:
- Moving tag (`api`, `dashboard`, `mcp`) — what the deployment currently points to by default.
- Git-sha tag (`api-<short-sha>`, etc.) — immutable rollback reference (`git rev-parse --short HEAD`).

Both point at the same digest; pushing both is cheap since buildx reuses the already-uploaded layers.

## Verifying what actually got pushed

```bash
docker buildx imagetools inspect <repo>:<tag>
```

Look for the entry with `Platform: linux/arm64` — **that manifest's digest** (not the top-level image-index digest) is what belongs in the deployment `values.yaml`. A second entry with `Platform: unknown/unknown` is buildx's provenance/attestation manifest — ignore it.

Alternative: `aws ecr describe-images --repository-name nca-497-5/ai-memory --region eu-central-1` lists all digests/tags directly from ECR.

## Updating the deployment repo

`~/GIT/nip-application-deployment/deployments/dev-silver/mem0-server/values.yaml` has three blocks (`api:`, `dashboard:`, `mcp:`), each with `image.repository`, `image.tag`, `image.digest`. Only the `digest:` line per component needs to change — `repository` and `tag` stay the same.

`build-and-push.sh` does this automatically: for each component it finds the top-level `<component>:` block (regex-scoped, so `qdrant:`, `database:`, etc. are untouched) and replaces the first `digest: sha256:...` line inside it, using the arm64 manifest digest from the verification step (not the image-index digest). It prints a `git diff` of the result. Override the target file with `VALUES_FILE=/path/to/values.yaml`, or skip the step entirely with `--skip-values-update`.

If doing it by hand instead, the same rule applies: replace only the `digest:` value inside the matching component's block.

**That repo's `develop` branch is scanned by an ArgoCD ApplicationSet with automated sync (`selfHeal`, `prune`) targeting the live `dev-silver` cluster.** The script only edits the file — it never runs `git add`/`commit`/`push`. Editing and committing locally is safe and expected. **`git push` to `origin/develop` is a real, immediate deploy action to a shared environment — always get explicit user confirmation first.**

## Timing expectations (QEMU-emulated arm64 build on this x86 host)

| Step | Native (amd64) | Emulated (arm64) |
|---|---|---|
| `pnpm install` (dashboard, 525 pkgs) | ~50s | ~50–60s (network-bound; emulation barely matters) |
| `next build` compile only | ~20s | ~3.5min |
| `next build` full (incl. static gen + trace collection) | ~90s | ~7–10min |
| `pip install` (api, ~90 pkgs) | fast | ~2–3min |
| `pip install` (mcp, ~70 pkgs) | fast | ~1.5min |

If a step shows zero new log output for 10+ minutes, don't assume it's hung — check the process is still alive (`ps -p <pid>`) before killing anything. This WSL VM also appears to idle-suspend real build progress during long unattended waits; polling every 1–3 minutes (instead of waiting 10+ minutes blind) keeps it awake and shows visible incremental progress.
