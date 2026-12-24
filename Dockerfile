# syntax=docker/dockerfile:1

FROM ghcr.io/astral-sh/uv:0.14.0@sha256:63f073253f2826c7776cfd6072c08003422c4ada0ed87c7edc734ad2358f2c7f AS uv-bin

FROM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

ARG GH_VERSION=2.108.0
ARG GH_SHA256_AMD64=09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e
ARG GH_SHA256_ARM64=46bb1b078dc84ce817b6a14dc1eeb3e1d7c7e6c16f61a84b73ed8a2f4466df02
ARG OPENCODE_VERSION=2.6.7
ARG OPENCODE_SHA256_AMD64=528ca8f31e1260ac12e3a1898227637fec5254fd0286f0b56dbe740b8ba87217
ARG OPENCODE_SHA256_ARM64=0dfa90d9c80b232d017b6d14432306e47ed491eb9e99efdf2a8c2b4e261ee184
ARG PI_VERSION=1.11.0
ARG PI_SHA256_AMD64=347e2f9f2a33eca08b60587e227ea9262772bf1f344708a9b7fc31f7d2bcb6ba
ARG PI_SHA256_ARM64=d13dfb0ea87bbac2b740b7a290e44aeded314aef8376a709cb01254528186ca9
ARG PYTHON_VERSION=3.13

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    PYTHONUNBUFFERED=1 \
    TERM=xterm-256color \
    HOME=/home/agent \
    PATH="/home/agent/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    UV_PYTHON_INSTALL_DIR=/opt/uv/python \
    UV_CACHE_DIR=/home/agent/.cache/uv

LABEL org.opencontainers.image.title="research-agent" \
      org.opencontainers.image.description="Sandbox image for research: minimal LaTeX, uv/Python, git/gh, build toolchain, Pi and OpenCode agents" \
      org.opencontainers.image.source="https://github.com/sorend/research-agent"

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash ca-certificates curl wget file unzip procps tzdata tini passwd \
      git git-lfs openssh-client jq ripgrep fd-find \
      gcc g++ gfortran make pkg-config \
      pandoc poppler-utils ghostscript sqlite3 \
      texlive-latex-base texlive-latex-recommended texlive-fonts-recommended \
      texlive-bibtex-extra biber latexmk \
 && rm -rf /var/lib/apt/lists/* \
 && ln -s "$(command -v fdfind)" /usr/local/bin/fd \
 && git lfs install --system

COPY --from=uv-bin /uv /uvx /usr/local/bin/

RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) gh_sha="$GH_SHA256_AMD64"; oc_sha="$OPENCODE_SHA256_AMD64"; oc_arch=x64; pi_sha="$PI_SHA256_AMD64"; pi_arch=x64 ;; \
      arm64) gh_sha="$GH_SHA256_ARM64"; oc_sha="$OPENCODE_SHA256_ARM64"; oc_arch=arm64; pi_sha="$PI_SHA256_ARM64"; pi_arch=arm64 ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/gh.tar.gz "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${arch}.tar.gz"; \
    echo "${gh_sha}  /tmp/gh.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/gh.tar.gz -C /tmp; \
    install -m 0755 "/tmp/gh_${GH_VERSION}_linux_${arch}/bin/gh" /usr/local/bin/gh; \
    curl -fsSL -o /tmp/opencode.tar.gz "https://github.com/anomalyco/opencode/releases/download/v${OPENCODE_VERSION}/opencode-linux-${oc_arch}.tar.gz"; \
    echo "${oc_sha}  /tmp/opencode.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/opencode.tar.gz -C /tmp opencode; \
    install -m 0755 /tmp/opencode /usr/local/bin/opencode; \
    curl -fsSL -o /tmp/pi.tar.gz "https://github.com/earendil-works/pi/releases/download/v${PI_VERSION}/pi-linux-${pi_arch}.tar.gz"; \
    echo "${pi_sha}  /tmp/pi.tar.gz" | sha256sum -c -; \
    mkdir -p /opt/pi; \
    tar -xzf /tmp/pi.tar.gz -C /opt/pi --strip-components=1; \
    ln -s /opt/pi/pi /usr/local/bin/pi; \
    chmod -R a+rX /opt/pi; \
    rm -rf "/tmp/gh_${GH_VERSION}_linux_${arch}" /tmp/gh.tar.gz /tmp/opencode /tmp/opencode.tar.gz /tmp/pi.tar.gz

RUN groupadd --gid 1000 agent \
 && useradd --uid 1000 --gid agent --create-home --home-dir /home/agent --shell /bin/bash agent \
 && mkdir -p /workspace \
 && uv python install "$PYTHON_VERSION" \
 && ln -s "$(uv python find)" /usr/local/bin/python3 \
 && ln -s "$(uv python find)" /usr/local/bin/python \
 && chmod -R a+rX "$UV_PYTHON_INSTALL_DIR" \
 && chown -R agent:agent /home/agent /workspace

USER agent
WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]
