# pi-ollama-mac

Run [pi.dev](https://pi.dev) inside an isolated, rootless, throwaway [Podman](https://podman.io) container on macOS while [Ollama](https://ollama.com) runs natively on your Mac with Apple Silicon Metal GPU acceleration — zero third-party cloud API dependencies.

- **Sandboxed workspace:** Only a single host directory (`~/pi-workspace` by default) is shared with the container as `/workspace`. Your home folder, SSH keys, and other repositories remain invisible to the agent.
- **Native GPU speed:** Ollama runs directly on macOS so local LLMs use Metal and unified memory at full speed.
- **Batteries-included toolchains:** Preloaded with **Go** (`go`, `gopls`, `dlv`, `golangci-lint`, `staticcheck`, etc.), **Lean 4 + Mathlib** helpers (persisted in a dedicated volume), Python 3, Node.js 22, Git, `ripgrep`, `fd`, plus optional **Rust** (`WITH_RUST=1`) and **TeX Live (LaTeX)** (`WITH_LATEX=1`) bundles.

---

## Table of Contents

- [Architecture](#architecture)
- [Prerequisites & Installation](#prerequisites--installation)
- [Host Ollama Configuration](#host-ollama-configuration)
- [Quick Start](#quick-start)
- [Make Targets](#make-targets)
- [Configuration Variables](#configuration-variables)
- [Security Model & Shared Workspace](#security-model--shared-workspace)
- [What Persists Between Runs](#what-persists-between-runs)
- [Go Toolchain](#go-toolchain)
- [Lean 4 & Mathlib Toolchain](#lean-4--mathlib-toolchain)
- [Optional Rust Toolchain](#optional-rust-toolchain)
- [Optional LaTeX Toolchain](#optional-latex-toolchain)
- [Choosing a Model](#choosing-a-model)
- [Troubleshooting](#troubleshooting)
- [Repository Structure](#repository-structure)
- [License](#license)

---

## Architecture

```mermaid
flowchart LR
    subgraph Mac["macOS host"]
        Ollama["Ollama.app (Metal GPU), localhost:11434"]
        HostWS["~/pi-workspace (HOST_DIR)"]
        subgraph VM["Podman machine (Linux VM)"]
            subgraph C["pi-dev container (user: pi)"]
                Pi["pi CLI + pi-local extension"]
                WS["/workspace"]
            end
            VolSessions[("pi-dev-sessions volume")]
            VolGo[("pi-dev-go-cache volume")]
            VolCargo[("pi-dev-cargo-cache volume")]
            VolLean[("pi-dev-lean volume")]
        end
    end
    Pi -- "http://host.containers.internal:11434/v1" --> Ollama
    WS <-- "bind mount" --> HostWS
    Pi -- "session history" --> VolSessions
    C -- "Go mod & build cache" --> VolGo
    C -- "Cargo & sccache" --> VolCargo
    C -- "elan + Lean 4 + Mathlib" --> VolLean
```

- **Ollama** runs natively on macOS and serves your downloaded models over `localhost:11434`.
- **pi** starts in a fresh, ephemeral container on every `make run` and reaches host Ollama via `host.containers.internal` (injected automatically by Podman).
- **`~/pi-workspace`** (configurable via `HOST_DIR`) is the only host directory mounted into the container (`/workspace`).

---

## Prerequisites & Installation

**Supported hardware:** Apple Silicon Macs (M1/M2/M3/M4+) are strongly recommended for Metal GPU acceleration; Intel Macs (`amd64`) are also supported by the container build.

### 1. Xcode Command Line Tools (`make`, `curl`, `git`)

If not already installed on your Mac:

```bash
xcode-select --install
```

### 2. Install Podman & Initialize the Podman Machine

You can install either the lightweight Podman CLI or Podman Desktop (GUI):

**Via Homebrew:**

```bash
# Podman CLI (required):
brew install podman

# Optional GUI app (adds menu bar controls and start-at-login support):
brew install --cask podman-desktop
```

**Or via Direct Installer:** Download from [podman-desktop.io](https://podman-desktop.io) or [podman.io](https://podman.io).

Next, create and start the Podman Linux VM. Allocate **at least 8 GB of RAM** so heavy toolchains like Lean 4 / Mathlib have enough memory:

```bash
podman machine init --memory 8192
podman machine start
```

Verify the machine is running:

```bash
podman machine list
```

> [!TIP]
> If you already created a Podman machine earlier with Podman's default 2 GB RAM allocation, resize it with:
> ```bash
> podman machine stop
> podman machine set --memory 8192
> podman machine start
> ```

### 3. Install Ollama for macOS (`Ollama.app`)

Install the official macOS **Ollama.app** bundle (which provides both the menu bar app and the `ollama` CLI):

**Via Homebrew Cask (recommended):**

```bash
brew install --cask ollama-app
open -a Ollama
```

**Or via Direct Download:**

1. Download **Ollama for macOS** from [ollama.com/download](https://ollama.com/download).
2. Move `Ollama.app` into `/Applications` and launch it once so the Ollama icon appears in the macOS menu bar.

> [!WARNING]
> **Install the `ollama-app` cask (or `Ollama.app` from ollama.com), not the CLI-only `brew install ollama` formula.**
> [`scripts/ollama-host.sh`](./scripts/ollama-host.sh) manages `Ollama.app` via `launchctl` and integrates with the app's **Settings → Context length** slider. If the CLI-only Homebrew formula is detected, `make check` and `make ollama-status` will warn you and print commands to switch cleanly:
> ```bash
> brew services stop ollama 2>/dev/null || true
> brew uninstall ollama && brew install --cask ollama-app
> ```

---

## Host Ollama Configuration

> [!IMPORTANT]
> Ollama defaults to a **4096-token context window**, even when the underlying model supports 32k–128k+ tokens. `pi`'s system prompt, tool definitions, and multi-turn conversation history quickly exceed 4096 tokens, causing truncated or broken tool calls (`truncated = 1`). Because Ollama runs on macOS, configure this on the host before starting `pi`.

The Makefile wraps [`scripts/ollama-host.sh`](./scripts/ollama-host.sh) to apply Apple Silicon memory optimizations via `launchctl` and restart `Ollama.app` cleanly.

### Step 1: Set the context window in `Ollama.app` (recommended)

1. Click the **Ollama** icon in the macOS menu bar → **Settings**.
2. Adjust the **Context length** slider (for example, `32k`, `64k`, or `128k`).
3. The app persists this setting across restarts and reboots automatically.

Pick a value your model supports (`ollama show <model> | grep -i context`). Setting the slider higher than the model's trained maximum does not add usable context and may still reserve extra memory.

### Step 2: Apply Flash Attention / KV cache settings and restart

```bash
make ollama-config    # enable flash attention / KV cache precision, clear stale launchctl context overrides, restart Ollama.app
make ollama-persist   # optional: install a LaunchAgent so memory settings survive macOS reboots
make ollama-status    # inspect active launchctl settings and loaded model context (ollama ps)
```

| Variable | Default | Ollama env var | Description |
| :--- | :--- | :--- | :--- |
| `CONTEXT_LENGTH` | *(empty)* | `OLLAMA_CONTEXT_LENGTH` | Empty lets the **Ollama.app Settings slider** control context length (and clears any old `launchctl` value). Set a number to override via `launchctl`. |
| `FLASH_ATTENTION` | `1` | `OLLAMA_FLASH_ATTENTION` | Faster, lower-memory attention on Apple Silicon. Required when using a quantized KV cache. |
| `KV_CACHE_TYPE` | `f16` | `OLLAMA_KV_CACHE_TYPE` | KV cache precision: `f16` (full precision), `q8_0` (~50% KV memory with minimal quality impact), or `q4_0` (~25% KV memory). |

Example with quantized KV cache to halve context memory usage:

```bash
make ollama-config KV_CACHE_TYPE=q8_0
make ollama-persist KV_CACHE_TYPE=q8_0
```

### Sizing the context window

KV cache memory scales linearly with context length on top of model weights:

| Mac Unified Memory | Suggested Context Length (27B-class model) |
| :--- | :--- |
| 32 GB | `32k` with `KV_CACHE_TYPE=q8_0` |
| 48 – 64 GB | `64k` |
| 96 – 128 GB+ | `128k` (or higher if the model supports it) |

After sending a prompt, run `make ollama-status` to inspect `ollama ps` — the `CONTEXT` column confirms the active context window and `SIZE` shows total memory use.

### Overriding the context window with `launchctl`

Use this only if your `Ollama.app` build lacks a context slider or you prefer `launchctl` control (avoid mixing both methods at once):

```bash
make ollama-config CONTEXT_LENGTH=131072    # current login session
make ollama-persist CONTEXT_LENGTH=131072   # persist across reboots
```

To return control to the app slider, run `make ollama-config` (with `CONTEXT_LENGTH` unset) followed by `make ollama-persist` (or `make ollama-unpersist`).

> [!NOTE]
> Avoid running `killall Ollama; open -a Ollama` manually — `killall` returns before `Ollama.app` finishes shutting down, causing LaunchServices `error -600`. Use `make restart-ollama`, which waits for clean termination before relaunching.

---

## Quick Start

Run all commands from the root of this repository:

```bash
# 1. Configure host Ollama memory settings and restart Ollama.app
#    (also set Settings -> Context length in Ollama.app)
make ollama-config

# 2. Download the default model (qwen3.8:27b), or choose another model
make pull

# 3. Build the container image (Node 22, pi.dev, extensions, Go, Lean helpers, dev tools)
make build

# 4. Verify Podman, ~/pi-workspace, container-to-Ollama connectivity, and model availability
make check

# 5. Start an interactive pi session in /workspace (= ~/pi-workspace)
make run
```

### Common variations

```bash
# Pull and run a different model
make pull MODEL=qwen2.5-coder:14b
make run MODEL=qwen2.5-coder:14b

# List models currently available on host Ollama
make models

# Mount a specific host folder as /workspace for this session
make run HOST_DIR=~/projects/sandbox-experiment

# Start pi with an initial prompt
make run PROMPT="Create a Go CLI that benchmarks concurrent HTTP endpoints."

# Build the container image with optional Rust and/or TeX Live (LaTeX) toolchains
make build WITH_RUST=1
make build WITH_LATEX=1
make build WITH_RUST=1 WITH_LATEX=1
```

---

## Make Targets

| Target | Description |
| :--- | :--- |
| `make help` | Show available targets and active configuration values (default target). |
| `make pull` | Download `MODEL` onto host Ollama (`make pull MODEL=...`). |
| `make build` | Build the container image `localhost/pi-dev:latest` (pass `WITH_RUST=1` and/or `WITH_LATEX=1` for optional toolchains). |
| `make rebuild` | Rebuild without cache and pull a fresh base image (picks up latest `pi.dev`, Go, and Rust releases). |
| `make run` | Start `pi` in a fresh, ephemeral container (`~/pi-workspace` mounted at `/workspace`). Builds image first if missing. |
| `make shell` | Open an interactive `bash` shell in a fresh container with the same mounts and security flags. |
| `make models` | List models available on host Ollama as seen from inside the container. |
| `make check` | Verify Podman VM status, `HOST_DIR`, `Ollama.app` installation, container-to-host connectivity, and `MODEL`. |
| `make version` | Display `pi`, Node.js, Python, Git, Go, Go tools, optional Rust/LaTeX, and Lean versions in the image. |
| `make lean-setup` | One-time installation of `elan`, Lean 4, and prebuilt Mathlib into the `pi-dev-lean` volume (~7 GB). |
| `make lean-update` | Update the shared Lean environment to the latest Mathlib release. |
| `make lean-check FILE=proof.lean` | Verify a `.lean` proof inside `HOST_DIR` against Mathlib (rejects `sorry`). |
| `make ollama-config` | Apply `FLASH_ATTENTION` / `KV_CACHE_TYPE` (and optional `CONTEXT_LENGTH`) via `launchctl` and restart `Ollama.app`. |
| `make restart-ollama` | Cleanly quit and relaunch `Ollama.app` (avoids LaunchServices `error -600`). |
| `make ollama-persist` | Install a macOS LaunchAgent so host Ollama settings survive reboots. |
| `make ollama-unpersist` | Remove the LaunchAgent installed by `make ollama-persist`. |
| `make ollama-status` | Show `Ollama.app` status, `launchctl` variables, persistence state, and `ollama ps`. |
| `make clean` | Delete the `localhost/pi-dev:latest` container image. |
| `make clean-state` | Delete the `pi-dev-sessions` conversation history volume. |
| `make clean-go-cache` | Delete the `pi-dev-go-cache` Go module and build cache volume. |
| `make clean-cargo-cache` | Delete the `pi-dev-cargo-cache` Cargo registry/git and `sccache` volume. |
| `make clean-lean` | Delete the `pi-dev-lean` Lean 4 / Mathlib volume. |

---

## Configuration Variables

Override any variable on the command line (for example, `make run MODEL=qwen2.5-coder:14b HOST_DIR=~/scratch`):

| Variable | Default | Description |
| :--- | :--- | :--- |
| `MODEL` | `qwen3.8:27b` | Ollama model tag used by `pi` and `make pull`. |
| `HOST_DIR` | `$(HOME)/pi-workspace` | Host directory bind-mounted at `/workspace` inside the container (auto-created if missing). |
| `WITH_RUST` | `0` | Set to `1` during `make build` / `make rebuild` to install the Rust toolchain and developer tools. |
| `WITH_LATEX` | `0` | Set to `1` during `make build` / `make rebuild` to install the TeX Live LaTeX toolchain. |
| `PROMPT` | *(empty)* | Optional initial prompt passed directly to `pi` on `make run`. |
| `OLLAMA_PORT` | `11434` | Host Ollama listening port. |
| `OLLAMA_URL` | `http://host.containers.internal:11434` | Ollama endpoint as reached from inside the container. |
| `IMAGE` | `localhost/pi-dev:latest` | Container image name and tag. |
| `ENGINE` | `podman` | Container runtime CLI (`podman` is the tested target). |
| `STATE_VOLUME` | `pi-dev-sessions` | Named volume storing `pi` session history across runs. |
| `STATE_PATH` | `/home/pi/.pi/agent/sessions` | Container mount point for `STATE_VOLUME`. |
| `PI_UID` / `PI_GID` | `1000` | UID and GID of the unprivileged `pi` user inside the container. |
| `GO_VERSION` | *(empty: pinned in `Dockerfile`, currently `1.27.3`)* | Override Go version at build time (`make build GO_VERSION=1.27.4`). |
| `GO_CACHE_VOLUME` | `pi-dev-go-cache` | Named volume persisting Go module downloads, build cache, and `golangci-lint` cache. |
| `GO_CACHE_PATH` | `/home/pi/.cache/go` | Container mount point for `GO_CACHE_VOLUME`. |
| `RUST_VERSION` | `stable` | Rust toolchain installed via `rustup` when `WITH_RUST=1` (e.g., `make build WITH_RUST=1 RUST_VERSION=1.85.0`). |
| `CARGO_CACHE_VOLUME` | `pi-dev-cargo-cache` | Named volume persisting Cargo crate registry/git downloads and `sccache` compiled artifacts. |
| `CARGO_CACHE_PATH` | `/home/pi/.cache/cargo` | Container mount point for `CARGO_CACHE_VOLUME`. |
| `LEAN_VOLUME` | `pi-dev-lean` | Named volume holding `elan`, the Lean 4 toolchain, and prebuilt Mathlib. |
| `LEAN_PATH` | `/home/pi/.lean` | Container mount point for `LEAN_VOLUME`. |
| `LEAN_MIN_MEM_MB` | `8192` | Podman VM memory threshold (MB) below which `lean-setup` / `lean-update` emit a warning. |
| `FILE` | *(empty)* | Proof path (relative to `HOST_DIR`) verified by `make lean-check`. |
| `CONTEXT_LENGTH` | *(empty)* | Optional `launchctl` context-length override (`ollama-*` targets). Empty defers to the `Ollama.app` slider. |
| `FLASH_ATTENTION` | `1` | Host Ollama Flash Attention flag (`ollama-*` targets). |
| `KV_CACHE_TYPE` | `f16` | Host Ollama KV cache precision: `f16`, `q8_0`, or `q4_0` (`ollama-*` targets). |

---

## Security Model & Shared Workspace

| Control | Implementation |
| :--- | :--- |
| **Single shared host directory** | Only `HOST_DIR` (`~/pi-workspace` by default) is bind-mounted into `/workspace`. Your macOS home directory, `~/.ssh`, credentials, and other repositories are not mounted. |
| **Repo-exposure guard** | `make check` / `make run` automatically checks whether this repository resides inside `HOST_DIR` and warns you if mounting `HOST_DIR` would expose the repository itself to the agent. |
| **Unprivileged container user** | `pi` runs as non-root user `pi` (`UID 1000`), never `root`. |
| **Seamless macOS file ownership** | On rootless Podman machines, `--userns=keep-id` maps your macOS user to `pi`, so files created in `~/pi-workspace` belong to your Mac user. |
| **Dropped Linux capabilities** | `--cap-drop=ALL` removes all Linux kernel capabilities. |
| **No privilege escalation** | `--security-opt=no-new-privileges` blocks setuid/setgid privilege elevation. |
| **Throwaway container filesystem** | `--rm` destroys the container on exit. Packages installed ad-hoc by the agent (`pip`, `npm`, `go install`, `cargo install`) do not carry over to future runs. |
| **Outbound network access** | **Enabled** so the agent can fetch public `go`, `cargo`, `npm`, and `pip` dependencies during tasks. |

> [!WARNING]
> Anything inside `HOST_DIR` (`~/pi-workspace`) can be read, modified, or deleted by the agent. Only place files or scratch projects in `HOST_DIR` that you intend to expose to `pi`, and avoid cloning unrelated repositories inside `HOST_DIR`.

---

## What Persists Between Runs

| Data | Location | Persists? |
| :--- | :--- | :--- |
| Workspace files created in `/workspace` | `~/pi-workspace` (`HOST_DIR`) on your Mac | **Yes** |
| `pi` conversation / session history | `pi-dev-sessions` Podman volume | **Yes** (reset with `make clean-state`) |
| Go module downloads, build cache, `golangci-lint` cache | `pi-dev-go-cache` Podman volume | **Yes** (reset with `make clean-go-cache`) |
| Cargo crate registry/git downloads, `sccache` build cache | `pi-dev-cargo-cache` Podman volume | **Yes** (reset with `make clean-cargo-cache`) |
| `elan`, Lean 4 toolchain, shared Mathlib project | `pi-dev-lean` Podman volume | **Yes** (reset with `make clean-lean`) |
| `settings.json` / `models.json` | Baked into image; entrypoint injects `MODEL` and `OLLAMA_URL` per run | Reset each run |
| Ad-hoc packages installed by the agent (`pip`, `npm`, `go install`, `cargo install`) | Ephemeral container filesystem | **No** |

To customize `pi` defaults permanently (timeouts, packages, preferences), edit [`config/settings.json`](./config/settings.json) or [`config/models.json`](./config/models.json) and run `make build`.

### Pre-installed `pi.dev` Extensions

- `npm:@monroewilliams/pi-local` — routes requests cleanly to your local Ollama endpoint
- `npm:@therynamo/pi-agent-time` — displays per-turn and cumulative response durations in the status bar
- `npm:pi-token-speed` — displays live tokens-per-second (TPS) and Time-to-First-Token (TTFT) while streaming

---

## Go Toolchain

The image installs the official Go distribution from `go.dev` (pinned to **1.27.3** with SHA-256 verification during build) alongside standard Go developer tools in `/opt/go-tools/bin` (owned by `root`, so the agent cannot tamper with them):

| Tool | Purpose |
| :--- | :--- |
| `go` | Compiler, `go test`, `go mod`, `go vet`, `gofmt` |
| `gopls` | Official Go language server |
| `dlv` | Delve debugger (`dlv debug`, `dlv test`) |
| `golangci-lint` | Fast Go meta-linter suite |
| `staticcheck` | Advanced Go static analysis |
| `goimports` | Formats code and manages imports |
| `gofumpt` | Stricter formatter (`gofmt` superset) |
| `govulncheck` | Scans dependencies against the Go vulnerability database |
| `gotests` | Generates table-driven unit tests |
| `mockgen` | Generates interface mocks (`go.uber.org/mock`) |

### Caching & Upgrading

- **Persistent caches:** `GOMODCACHE`, `GOCACHE`, and `GOLANGCI_LINT_CACHE` live in the `pi-dev-go-cache` volume so modules and compiled artifacts carry across container runs. Clear anytime with `make clean-go-cache`.
- **Upgrade Go tools:** Run `make rebuild` to fetch the latest releases of `gopls`, `dlv`, `golangci-lint`, etc.
- **Upgrade Go version:** Build temporarily with `make build GO_VERSION=1.27.4` (verified against Google's `.sha256` checksum endpoint), or update `GO_VERSION` and `GO_SHA256_*` in [`Dockerfile`](./Dockerfile). Projects specifying a newer Go version in `go.mod` also auto-download toolchains into the cache volume via Go's default `GOTOOLCHAIN=auto`.

### Limitations

- **Public modules only:** No SSH keys or GitHub tokens are mounted into the container.
- **`dlv attach`:** `dlv debug` and `dlv test` work out of the box, whereas attaching to an unrelated PID (`dlv attach`) is blocked because `--cap-drop=ALL` drops `CAP_SYS_PTRACE`.

---

## Lean 4 & Mathlib Toolchain

Lean 4 and [Mathlib](https://github.com/leanprover-community/mathlib4) live in a dedicated `pi-dev-lean` volume (mounted at `/home/pi/.lean`) rather than inside the container image. This keeps `make build` and `make rebuild` lightweight and avoids re-downloading ~5 GB of Mathlib caches.

| Component | Location | Footprint |
| :--- | :--- | :--- |
| `lean-setup`, `lean-check` scripts | Container image (`/usr/local/bin`) | A few KB |
| `elan` + Lean 4 + shared Mathlib project (`~/.lean/MathlibEnv`) | `pi-dev-lean` Podman volume | ~7 GB |
| Proof files (`.lean`) | `~/pi-workspace` (`/workspace`) | Small |

### One-Time Setup

Ensure your Podman machine has at least **8 GB of RAM** (see [Prerequisites & Installation](#2-install-podman--initialize-the-podman-machine)), then run:

```bash
make build
make lean-setup   # installs elan, Lean 4, and prebuilt Mathlib (~1.5 GB download), then runs a smoke test
make version      # confirms the installed Lean version
```

### Checking Proofs

- **Inside `pi`:** [`config/AGENTS.md`](./config/AGENTS.md) instructs the agent to write standalone `.lean` files in `/workspace` (starting with `import Mathlib`) and verify them with `lean-check <file.lean>`.
- **From macOS:**
  ```bash
  make lean-check FILE=my_proof.lean   # path is relative to HOST_DIR (~/pi-workspace)
  ```

`lean-check` compiles each file against the shared Mathlib environment (`lake env lean`) and succeeds **only** if Lean exits cleanly with zero errors **and** zero `sorry` declarations (pass `lean-check --allow-sorry` inside the container when drafting partial proofs).

### Updating & Reclaiming Disk Space

- **Update to latest Mathlib:** `make lean-update`
- **Reclaim ~7 GB volume:** `make clean-lean`

---

## Optional Rust Toolchain

To keep default builds lean, Rust is **not** installed by default (`WITH_RUST=0`). Build with `WITH_RUST=1` (~1.2 GB added to the image) to include the official `rustup` toolchain (`--profile minimal` to omit ~450 MB of offline HTML docs) alongside standard Rust developer tools:

```bash
make build WITH_RUST=1
make version   # confirms rustc, cargo, clippy, rustfmt, rust-analyzer, and rust tools
```

You can pin a specific Rust release or combine optional toolchains:

```bash
make build WITH_RUST=1 RUST_VERSION=1.85.0
make build WITH_RUST=1 WITH_LATEX=1
```

| Tool / Package | Purpose |
| :--- | :--- |
| `rustc` & `cargo` | Rust compiler, package manager, `cargo test`, `cargo check` |
| `clippy` (`cargo clippy`) | Official Rust linter |
| `rustfmt` (`cargo fmt`) | Official Rust code formatter |
| `rust-analyzer` + `rust-src` | Official Rust LSP server and standard library sources |
| `cargo-nextest` (`cargo nextest`) | Fast Rust test runner (`/opt/rust-tools/bin`, root-owned) |
| `cargo-audit` (`cargo audit`) | Scans `Cargo.lock` against the RustSec advisory database (`/opt/rust-tools/bin`) |
| `sccache` | Shared Rust compiler cache enabled automatically via `RUSTC_WRAPPER=sccache` |
| `pkg-config` & `libssl-dev` | Headers and build metadata for crates linking OpenSSL / system C libraries |

### Caching & Upgrading

- **Persistent Cargo & `sccache` caches:** `CARGO_HOME` (`/home/pi/.cache/cargo`) and `SCCACHE_DIR` (`/home/pi/.cache/cargo/sccache`) live in the `pi-dev-cargo-cache` volume so crate downloads (`registry/` and `git/`) and compiled crate artifacts carry across container runs and across separate projects in `/workspace`. Clear anytime with `make clean-cargo-cache`.
- **Ephemeral ad-hoc installs:** `CARGO_INSTALL_ROOT` points to `/home/pi/.cargo` on the container filesystem, so any `cargo install <tool>` run ad-hoc by the agent works during that session without persisting into future runs.
- **Upgrade Rust & tools:** Run `make rebuild WITH_RUST=1` to pull the newest `stable` Rust release and latest `cargo-nextest`, `cargo-audit`, and `sccache` binaries.

---

## Optional LaTeX Toolchain

To keep default builds smaller and faster, TeX Live is **not** installed by default (`WITH_LATEX=0`). If you want `pi` to author `.tex` documents and compile `.pdf` papers or TikZ diagrams inside `/workspace`, build the image with `WITH_LATEX=1`:

```bash
make build WITH_LATEX=1
make version   # confirms pdflatex and latexmk versions
```

| Included Package / Engine | Purpose |
| :--- | :--- |
| `pdflatex`, `xelatex`, `lualatex` | Standard and Unicode-aware LaTeX engines |
| `latexmk` | Automated multi-pass build tool (cross-references, TOCs, citations) |
| `biber` + `texlive-bibtex-extra` | Bibliography processing (`biblatex` / BibTeX) |
| `texlive-latex-recommended` & `texlive-latex-extra` | Common layout packages (`geometry`, `hyperref`, `booktabs`, `tcolorbox`, `listings`, etc.) |
| `texlive-fonts-recommended` & `lmodern` | Standard LaTeX and Latin Modern fonts |
| `texlive-science` & `texlive-pictures` | Math/science macros, algorithms, and `tikz` / `pgfplots` |

---

## Choosing a Model

On Apple Silicon, macOS, your apps, model weights, and the Ollama KV cache share unified memory:

| Mac Unified Memory | Suggested Model Size | Example |
| :--- | :--- | :--- |
| 16 GB | 7B – 8B | `qwen2.5-coder:7b` |
| 24 GB | 14B | `qwen2.5-coder:14b` |
| 32 GB – 48 GB | 27B – 32B | `qwen3.8:27b` |
| 64 GB – 96 GB | 27B – 32B+ with large context windows | `qwen3.8:27b` (64k–128k context) |
| 128 GB+ | 125B+ sparse MoE (MLX-accelerated) | `qwen3.8-flash-next:125b-mlx` |

If macOS begins swapping under heavy context usage, reduce the context length, enable `KV_CACHE_TYPE=q8_0`, or pick a smaller quantization/model.

---

## Troubleshooting

### `make check`: container cannot reach Ollama

Podman routes `host.containers.internal` to the Mac's `localhost:11434`. If container connectivity fails:

1. Verify Ollama is responding on macOS: `curl http://localhost:11434/api/version`.
2. Verify the Podman machine is running: `podman machine list`.
3. As a last resort, bind Ollama to all interfaces:
   ```bash
   launchctl setenv OLLAMA_HOST 0.0.0.0:11434
   make restart-ollama
   ```
   > [!CAUTION]
   > Binding to `0.0.0.0` exposes Ollama on your local network. Revert with `launchctl unsetenv OLLAMA_HOST && make restart-ollama`.

### Warning about Homebrew CLI-only `ollama` formula

If you previously ran `brew install ollama` instead of installing `Ollama.app`, `launchctl` GUI variables and `open -a Ollama` will not control the background `brew services` daemon. Switch to `Ollama.app` (your downloaded models in `~/.ollama` are preserved):

```bash
brew services stop ollama 2>/dev/null || true
brew uninstall ollama
brew install --cask ollama-app
open -a Ollama
```

### Error: `keep-id is only supported in rootless mode`

The Makefile detects rootless vs. rootful Podman machines automatically. If detection is overridden or fails on a rootful machine, disable namespace mapping:

```bash
make run USERNS=
```

### `pi` reports "Warning: No models available"

- List downloaded models: `make models` (or download the default model with `make pull`).
- Ensure `MODEL` includes the exact tag (e.g., `MODEL=qwen3.8:27b`, not `MODEL=qwen3.8`).

### Replies stop early or tool calls fail (`truncated`)

Host Ollama is likely still running with its default 4096-token context window. Send a prompt, then run `make ollama-status` and inspect the `CONTEXT` column in `ollama ps`. Adjust **Settings → Context length** in `Ollama.app` and run `make ollama-config` to clear any conflicting `launchctl` override.

### `open -a Ollama` fails with `error -600`

`Ollama.app` was still exiting when `open` ran. Use `make restart-ollama`, which waits for all `Ollama` processes to terminate before relaunching.

### Persisted settings don't apply immediately after a macOS reboot

If `Ollama.app` is configured to launch at login, macOS may start it before the LaunchAgent applies `launchctl setenv`. Either run `make restart-ollama` once after logging in or disable `Ollama.app`'s start-at-login toggle and launch it manually.

---

## Repository Structure

```text
pi-ollama-mac/
├── README.md              # Setup guide, security model, toolchains, troubleshooting
├── LICENSE                # Apache License 2.0
├── Dockerfile             # Node 22 + pi.dev + extensions + Go + Lean helpers + optional Rust/LaTeX
├── Makefile               # pull / build / run / shell / models / check / lean-* / ollama-* / clean-*
├── entrypoint.sh          # Configures pi for host Ollama + MODEL, enables sccache if present, runs checks
├── .containerignore       # Excludes docs, Makefile, and host scripts from build context
├── .gitignore             # Ignores macOS metadata, logs, and optional local workspace
├── config/
│   ├── settings.json      # Clean pi.dev settings template (baked into the image)
│   ├── models.json        # Ollama OpenAI-compatible provider template
│   └── AGENTS.md          # Container environment notes for the agent (workspace & Lean)
├── lean/
│   ├── lean-setup         # Installs elan, Lean 4, and prebuilt Mathlib into pi-dev-lean volume
│   └── lean-check         # Verifies standalone .lean proofs against Mathlib (rejects sorry)
└── scripts/
    └── ollama-host.sh     # Host macOS helper for Ollama.app config, restart, status, and pull
```

---

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
