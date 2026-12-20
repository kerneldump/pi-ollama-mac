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
# - Optional Rust toolchain (rustup, clippy, rustfmt, rust-analyzer, rust-src,
#   cargo-nextest, cargo-audit, sccache) can be enabled at build time with
#   `make build WITH_RUST=1` (override toolchain via `RUST_VERSION=<version>`).
# ==============================================================================

# Required: Node 24+ (npm:context-mode uses Node's built-in node:sqlite FTS5 engine)
FROM docker.io/library/node:24-bookworm-slim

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
# Optional Rust toolchain (enable with: make build WITH_RUST=1)
#   - rustup + rustc, cargo, clippy, rustfmt, rust-analyzer, rust-src
#     -> /usr/local/rustup & /usr/local/cargo
#   - cargo-nextest, cargo-audit, sccache -> /opt/rust-tools/bin (root-owned)
# ------------------------------------------------------------------------------
ARG WITH_RUST=0
ARG RUST_VERSION=stable
RUN set -eu; \
    if [ "${WITH_RUST}" = "1" ] || [ "${WITH_RUST}" = "true" ]; then \
        arch="$(dpkg --print-architecture)"; \
        case "${arch}" in \
            amd64) binstall_target="x86_64-unknown-linux-musl" ;; \
            arm64) binstall_target="aarch64-unknown-linux-musl" ;; \
            *) echo "Unsupported architecture: ${arch}" >&2; exit 1 ;; \
        esac; \
        DEBIAN_FRONTEND=noninteractive apt-get update \
        && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            pkg-config \
            libssl-dev \
        && rm -rf /var/lib/apt/lists/*; \
        export RUSTUP_HOME=/usr/local/rustup \
               CARGO_HOME=/usr/local/cargo \
               PATH="/usr/local/cargo/bin:/opt/rust-tools/bin:${PATH}"; \
        curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
            | sh -s -- -y --no-modify-path --profile minimal \
                --default-toolchain "${RUST_VERSION}" \
                --component clippy,rustfmt,rust-analyzer,rust-src; \
        install -d /tmp/cargo-build /opt/rust-tools/bin; \
        curl --proto '=https' --tlsv1.2 -fsSL \
            "https://github.com/cargo-bins/cargo-binstall/releases/latest/download/cargo-binstall-${binstall_target}.tgz" \
            | tar -xzf - -C /tmp/cargo-build; \
        binstall_bin="$(find /tmp/cargo-build -type f -name cargo-binstall | head -n 1)"; \
        [ -n "${binstall_bin}" ] || { echo "ERROR: cargo-binstall binary not found in release archive" >&2; exit 1; }; \
        chmod 0755 "${binstall_bin}"; \
        ( \
            export CARGO_HOME=/tmp/cargo-build \
                   CARGO_INSTALL_ROOT=/opt/rust-tools; \
            "${binstall_bin}" -y cargo-nextest cargo-audit sccache \
        ); \
        rm -rf /tmp/cargo-build /root/.cargo /usr/local/cargo/registry /opt/rust-tools/.crates.toml /opt/rust-tools/.crates2.json; \
        chmod -R a+rX /usr/local/cargo /opt/rust-tools; \
        chmod -R a+rwX /usr/local/rustup; \
        [ -d "$(rustc --print sysroot)/lib/rustlib/src/rust/library" ]; \
        rustc --version; \
        cargo --version; \
        cargo clippy --version; \
        rustfmt --version; \
        rust-analyzer --version; \
        cargo nextest --version; \
        cargo audit --version; \
        sccache --version; \
        ls -1 /opt/rust-tools/bin; \
    else \
        echo "Skipping optional Rust toolchain (build with WITH_RUST=1 to include Rust)."; \
    fi

# ------------------------------------------------------------------------------
# Unprivileged runtime user (replaces the default "node" user, which uses uid 1000)
# ------------------------------------------------------------------------------
RUN userdel -r node 2>/dev/null || true \
    && groupadd -g "${PI_GID}" pi \
    && useradd -m -u "${PI_UID}" -g pi -s /bin/bash pi \
    && install -d -o pi -g pi /home/pi/go /home/pi/.cargo /home/pi/.cache /home/pi/.cache/go /home/pi/.cache/cargo /home/pi/.lean \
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
    RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/home/pi/.cache/cargo \
    CARGO_INSTALL_ROOT=/home/pi/.cargo \
    SCCACHE_DIR=/home/pi/.cache/cargo/sccache \
    ELAN_HOME=/home/pi/.lean/elan \
    LEAN_ENV_DIR=/home/pi/.lean/MathlibEnv \
    PATH=/home/pi/.local/bin:/home/pi/.pi/bin:/home/pi/.npm-global/bin:/home/pi/go/bin:/usr/local/go/bin:/opt/go-tools/bin:/home/pi/.cargo/bin:/usr/local/cargo/bin:/opt/rust-tools/bin:/home/pi/.lean/elan/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ------------------------------------------------------------------------------
# Install pi.dev CLI and extension packages
# ------------------------------------------------------------------------------
RUN mkdir -p "${NPM_CONFIG_PREFIX}" \
    && curl -fsSL "${PI_INSTALL_URL}" | sh \
    && command -v pi >/dev/null || { echo "ERROR: pi binary not found on PATH after install" >&2; exit 1; } \
    && pi --version \
    && if command -v rustc >/dev/null 2>&1; then rustc --version && cargo --version && sccache --version; fi

# Reference config templates; the entrypoint rewrites model and Ollama URL at start.
# AGENTS.md tells the agent about this environment (e.g. how to use lean-check).
COPY --chown=pi:pi config/settings.json config/models.json config/AGENTS.md /home/pi/.pi/agent/

RUN pi install npm:@monroewilliams/pi-local \
    && pi install npm:@therynamo/pi-agent-time \
    && pi install npm:pi-token-speed \
    && pi install npm:pi-lens \
    && pi install npm:pi-subagents \
    && pi install npm:context-mode \
    && pi list

# Session history lives here; the Makefile mounts a named volume on this path.
RUN mkdir -p /home/pi/.pi/agent/sessions

# Enable Node 24's on-disk V8 bytecode cache and pre-warm both V8 and jiti
# extension caches at build time so every ephemeral 'make run' starts hot.
# Redirect script stdout/stderr to /dev/null so pi's TUI OSC/CSI terminal
# queries are not echoed into the host terminal during 'podman build'.
ENV NODE_COMPILE_CACHE=/home/pi/.cache/node-compile-cache
RUN set -eu; \
    echo "Pre-warming Node V8 and jiti extension caches..."; \
    mkdir -p "${NODE_COMPILE_CACHE}" /tmp/pi-warmup; \
    printf '%s\n' \
        'const m = require("node:module");' \
        'process.on("exit", () => { if (m.flushCompileCache) m.flushCompileCache(); });' \
        > /tmp/flush-cache.cjs; \
    for _ in 1 2; do \
        (cd /tmp/pi-warmup && NODE_OPTIONS="--require /tmp/flush-cache.cjs" \
            timeout 30s /usr/bin/script -qec "PI_OFFLINE=1 PI_STARTUP_BENCHMARK=1 pi" /dev/null >/dev/null 2>&1 || true); \
        rm -rf /home/pi/.pi/agent/sessions/*; \
    done; \
    rm -rf /tmp/flush-cache.cjs /tmp/pi-warmup /home/pi/.pi/agent/sessions/*

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/pi-entrypoint"]
CMD ["pi"]
