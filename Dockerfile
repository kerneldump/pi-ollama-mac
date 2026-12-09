# ==============================================================================
# pi.dev agent container (macOS host + Podman)
#
# - pi.dev runs inside this container as an unprivileged user.
# - Ollama runs natively on the Mac host (Metal GPU acceleration) and is reached
#   through host.containers.internal (provided automatically by Podman).
# - A single host workspace folder (~/pi-workspace by default) is bind-mounted
#   at /workspace (see Makefile).
# - Includes a Go toolchain plus gopls, dlv, golangci-lint, staticcheck,
#   goimports, gofumpt, govulncheck, gotests and mockgen.
# - Lean 4 + Mathlib live in the persistent pi-dev-lean volume (~/.lean),
#   installed once with `make lean-setup`; proofs are checked with lean-check.
# - Optional LaTeX (TeX Live) bundle can be enabled at build time with
#   `make build WITH_LATEX=1`.
# ==============================================================================

FROM docker.io/library/node:22-bookworm-slim

ARG PI_UID=1000
ARG PI_GID=1000
ARG PI_INSTALL_URL=https://pi.dev/install.sh
ARG WITH_LATEX=0

# Go toolchain (official go.dev release). Checksums match GO_VERSION below; if you
# override GO_VERSION (make build GO_VERSION=x.y.z), the Makefile clears these and
# the build verifies against the official .sha256 file from dl.google.com instead.
ARG GO_VERSION=1.27.3
ARG GO_SHA256_AMD64=65efbc80fdc1fa2cd2631cad5b481777a68e8725f34e89f50fc6ac714e379b40
ARG GO_SHA256_ARM64=a06e99309dbcbdca1a8ccd2282c3ee146e55930886e26b4f1193269587165f49

# ------------------------------------------------------------------------------
# System packages / developer tooling available to the agent
# ------------------------------------------------------------------------------
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        jq \
        ripgrep \
        fd-find \
        python3 \
        python3-pip \
        python3-venv \
        build-essential \
        tini \
    && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

# ------------------------------------------------------------------------------
# Go toolchain -> /usr/local/go
# ------------------------------------------------------------------------------
RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "${arch}" in \
        amd64) sha="${GO_SHA256_AMD64}" ;; \
        arm64) sha="${GO_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture: ${arch}" >&2; exit 1 ;; \
    esac; \
    tarball="go${GO_VERSION}.linux-${arch}.tar.gz"; \
    curl -fsSLo /tmp/go.tgz "https://dl.google.com/go/${tarball}"; \
    if [ -z "${sha}" ]; then sha="$(curl -fsSL "https://dl.google.com/go/${tarball}.sha256")"; fi; \
    echo "${sha}  /tmp/go.tgz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/go.tgz; \
    rm -f /tmp/go.tgz; \
    /usr/local/go/bin/go version

# ------------------------------------------------------------------------------
# Go developer tools -> /opt/go-tools/bin (root-owned, so the agent can't modify them)
# Refresh to the newest releases with: make rebuild
# ------------------------------------------------------------------------------
RUN set -eu; \
    export PATH="/usr/local/go/bin:${PATH}" \
           GOBIN=/opt/go-tools/bin \
           GOPATH=/tmp/gopath \
           GOCACHE=/tmp/gocache; \
    go install golang.org/x/tools/gopls@latest; \
    go install github.com/go-delve/delve/cmd/dlv@latest; \
    go install honnef.co/go/tools/cmd/staticcheck@latest; \
    go install golang.org/x/tools/cmd/goimports@latest; \
    go install mvdan.cc/gofumpt@latest; \
    go install golang.org/x/vuln/cmd/govulncheck@latest; \
    go install github.com/cweill/gotests/gotests@latest; \
    go install go.uber.org/mock/mockgen@latest; \
    curl -fsSL https://raw.githubusercontent.com/golangci/golangci-lint/HEAD/install.sh \
        | sh -s -- -b /opt/go-tools/bin; \
    rm -rf /tmp/gopath /tmp/gocache; \
    ls -1 /opt/go-tools/bin

# ------------------------------------------------------------------------------
# Optional LaTeX toolchain (enable with: make build WITH_LATEX=1)
# ------------------------------------------------------------------------------
RUN set -eu; \
    if [ "${WITH_LATEX}" = "1" ] || [ "${WITH_LATEX}" = "true" ]; then \
        DEBIAN_FRONTEND=noninteractive apt-get update \
        && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            texlive-latex-recommended \
            texlive-latex-extra \
            texlive-fonts-recommended \
            texlive-science \
            texlive-pictures \
            texlive-xetex \
            texlive-luatex \
            texlive-bibtex-extra \
            lmodern \
            latexmk \
            biber \
        && rm -rf /var/lib/apt/lists/* \
        && pdflatex --version | head -n 1 \
        && command -v xelatex lualatex latexmk biber >/dev/null; \
    else \
        echo "Skipping optional LaTeX toolchain (build with WITH_LATEX=1 to include TeX Live)."; \
    fi

# ------------------------------------------------------------------------------
# Unprivileged runtime user (replaces the default "node" user, which uses uid 1000)
# ------------------------------------------------------------------------------
RUN userdel -r node 2>/dev/null || true \
    && groupadd -g "${PI_GID}" pi \
    && useradd -m -u "${PI_UID}" -g pi -s /bin/bash pi \
    && install -d -o pi -g pi /home/pi/go /home/pi/.cache /home/pi/.cache/go /home/pi/.lean \
    && mkdir -p /workspace \
    && chown pi:pi /workspace

COPY entrypoint.sh /usr/local/bin/pi-entrypoint
RUN chmod 0755 /usr/local/bin/pi-entrypoint

# Lean helpers (the toolchain and Mathlib themselves live in the pi-dev-lean volume)
COPY lean/lean-setup lean/lean-check /usr/local/bin/
RUN chmod 0755 /usr/local/bin/lean-setup /usr/local/bin/lean-check

USER pi
ENV HOME=/home/pi \
    NPM_CONFIG_PREFIX=/home/pi/.npm-global \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    GOPATH=/home/pi/go \
    GOMODCACHE=/home/pi/.cache/go/mod \
    GOCACHE=/home/pi/.cache/go/build \
    GOLANGCI_LINT_CACHE=/home/pi/.cache/go/golangci-lint \
    ELAN_HOME=/home/pi/.lean/elan \
    LEAN_ENV_DIR=/home/pi/.lean/MathlibEnv \
    PATH=/home/pi/.local/bin:/home/pi/.pi/bin:/home/pi/.npm-global/bin:/home/pi/go/bin:/usr/local/go/bin:/opt/go-tools/bin:/home/pi/.lean/elan/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ------------------------------------------------------------------------------
# Install pi.dev CLI and extension packages
# ------------------------------------------------------------------------------
RUN mkdir -p "${NPM_CONFIG_PREFIX}" \
    && curl -fsSL "${PI_INSTALL_URL}" | sh \
    && command -v pi >/dev/null || { echo "ERROR: pi binary not found on PATH after install" >&2; exit 1; } \
    && pi --version

# Reference config templates; the entrypoint rewrites model and Ollama URL at start.
# AGENTS.md tells the agent about this environment (e.g. how to use lean-check).
COPY --chown=pi:pi config/settings.json config/models.json config/AGENTS.md /home/pi/.pi/agent/

RUN pi install npm:@monroewilliams/pi-local \
    && pi install npm:@therynamo/pi-agent-time \
    && pi install npm:pi-token-speed

# Session history lives here; the Makefile mounts a named volume on this path.
RUN mkdir -p /home/pi/.pi/agent/sessions

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/pi-entrypoint"]
CMD ["pi"]
