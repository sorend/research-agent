# research-agent

Container image for use with [kubernetes-sigs/agent-sandbox](https://github.com/kubernetes-sigs/agent-sandbox): a long-lived, single-container research workspace running as user `agent` (uid 1000), with `/workspace` as the working directory and `sleep infinity` as the default command (agents are exec'd into the running container).

## Contents

- Base: `debian:trixie-slim` (digest-pinned in the `Dockerfile`)
- Minimal LaTeX: `texlive-latex-base`, `texlive-latex-recommended`, `texlive-fonts-recommended`, `texlive-bibtex-extra` (provides `biblatex.sty` on Debian), `biber`, `latexmk` (pdflatex + biblatex/biber; no XeLaTeX or `texlive-latex-extra`)
- Python via `uv` (pinned binary copied from the official `astral-sh/uv` image; CPython `3.13` pre-installed, `python3` on `PATH`)
- `git` + `git-lfs`, `gh` (pinned release, checksum-verified for amd64/arm64)
- Build toolchain: `gcc`, `g++`, `gfortran`, `make`, `pkg-config`
- Research utilities: `pandoc`, `poppler-utils`, `ghostscript`, `sqlite3`, `ripgrep`, `fd`, `jq`, `curl`/`wget`, `openssh-client`
- Agents: [Pi](https://pi.dev) and [OpenCode](https://opencode.ai), pinned standalone binaries (amd64/arm64, checksum-verified)

All tool versions are pinned as build args / digests at the top of the `Dockerfile`; bump them there (with new checksums) to upgrade.

## Build and test locally

```sh
make build            # host-arch image: ghcr.io/sorend/research-agent:dev
make smoke            # version, LaTeX+biber, uv, toolchain checks inside the image
make build-arm64      # arm64 variant (needs buildx; run via emulation or on an arm64 node)
```

## Publish

Pushes to `main` and `vX.Y.Z` tags run `.github/workflows/publish.yml`, which builds `linux/amd64,linux/arm64` and pushes to the repo's GHCR package (`ghcr.io/sorend/research-agent`): `:latest` and `:sha-<commit>` from `main`, plus `:X.Y.Z` and `:X.Y` from tags. Alternatively, with a logged-in Docker user that may push to GHCR:

```sh
make multi VERSION=0.1.0
```

## Use with agent-sandbox

`examples/sandbox-template.yaml` is a starter `SandboxTemplate` (agent-sandbox v1.0.14): adjust the namespace, pick a `storageClassName`, and create a `research-agent-secrets` Secret with any of `GH_TOKEN`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` (all optional in the template). Tokens are never baked into the image; Pi/OpenCode/`gh` config persists in the PVC mounted at `/home/agent`.

Once a `Sandbox` is created from the template, exec in as the agent user:

```sh
kubectl exec -it <sandbox-pod> -- pi
kubectl exec -it <sandbox-pod> -- opencode
```

## Design notes

- [Queue-minded orchestration for long-running research agents](docs/queue-orchestration.md) — research comparing queue+dispatcher on agent-sandbox vs Temporal, DBOS, Argo Workflows, KEDA, and Pi Durable (no implementation yet).
