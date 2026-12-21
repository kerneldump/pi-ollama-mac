# pi-ollama-mac

Run [pi.dev](https://pi.dev) inside an isolated, rootless, throwaway [Podman](https://podman.io) container on macOS while [Ollama](https://ollama.com) runs natively on your Mac with Apple Silicon Metal GPU acceleration — zero third-party cloud API dependencies.

- **Sandboxed workspace:** Only a single host directory (`~/pi-workspace` by default) is shared with the container as `/workspace`. Your home folder, SSH keys, and other repositories remain invisible to the agent.
- **Native GPU speed:** Ollama runs directly on macOS so local LLMs use Metal and unified memory at full speed.
- **Batteries-included toolchains:** Preloaded with **Go** (`go`, `gopls`, `dlv`, `golangci-lint`, `staticcheck`, etc.), **Lean 4 + Mathlib** helpers (persisted in a dedicated volume), Python 3, Node.js 24, Git, `ripgrep`, `fd`, plus optional **Rust** (`WITH_RUST=1`) and **TeX Live (LaTeX)** (`WITH_LATEX=1`) bundles.

---

## Table of Contents

- [Architecture](#architecture)
- [Prerequisites & Installation](#prerequisites--installation)
- [Quick Start](#quick-start)
- [Choosing a Model & Host Ollama Tuning](#choosing-a-model--host-ollama-tuning)
- [Security, Persistence & Cleanup](#security-persistence--cleanup)
- [Toolchains](#toolchains)
  - [Go](#go)
  - [Lean 4 & Mathlib](#lean-4--mathlib)
  - [Optional Rust](#optional-rust)
  - [Optional LaTeX](#optional-latex)
- [Reference: Make Targets & Variables](#reference-make-targets--variables)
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

```bash
xcode-select --install
```

### 2. Podman & Linux VM (8 GB+ RAM)

Install the Podman CLI (and optionally Podman Desktop) via Homebrew, or download from [podman.io](https://podman.io) / [podman-desktop.io](https://podman-desktop.io):

```bash
brew install podman
brew install --cask podman-desktop   # optional GUI + start-at-login support
```

Create and start the Podman Linux VM with **at least 8 GB of RAM** so heavy toolchains like Lean 4 / Mathlib have enough memory:

```bash
podman machine init --memory 8192
podman machine start
podman machine list
```

> [!TIP]
> If you already created a Podman machine with the default 2 GB RAM allocation, resize it with:
> ```bash
> podman machine stop && podman machine set --memory 8192 && podman machine start
> ```

### 3. Ollama for macOS (`Ollama.app`)

Install the official **Ollama.app** bundle (which provides both the menu bar app and the `ollama` CLI), or download it directly from [ollama.com/download](https://ollama.com/download) and move it to `/Applications`:

```bash
brew install --cask ollama-app
open -a Ollama
```

> [!WARNING]
> **Install the `ollama-app` cask (or `Ollama.app`), not the CLI-only `brew install ollama` formula.**
> [`scripts/ollama-host.sh`](./scripts/ollama-host.sh) manages `Ollama.app` via `launchctl` and integrates with its **Settings → Context length** slider. If you previously installed the CLI formula, see [Switching from Homebrew CLI `ollama`](#warning-about-homebrew-cli-only-ollama-formula).

---

## Quick Start

1. In the **Ollama** macOS menu bar icon → **Settings**, raise **Context length** from the `4k` default to `32k`–`128k` (see [memory sizing below](#choosing-a-model--host-ollama-tuning)).
2. From the root of this repository, run:

```bash
# 1. Enable Flash Attention / KV cache settings on macOS and restart Ollama.app
make ollama-config

# 2. Download the default model (qwen3.8:27b), or pass MODEL=<tag>
make pull

# 3. Build the container image (Node 24, pi.dev, extensions, Go, Lean helpers, dev tools)
make build

# 4. Verify Podman VM, ~/pi-workspace, container-to-Ollama connectivity, and model
make check

# 5. Start an interactive pi session in /workspace (= ~/pi-workspace)
make run
```

### Common Variations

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

## Choosing a Model & Host Ollama Tuning

On Apple Silicon, macOS, your apps, the Podman VM, model weights, and the Ollama KV cache all share unified memory:

| Mac Unified Memory | Suggested Model Size | Example `MODEL` | Suggested Context & KV Cache |
| :--- | :--- | :--- | :--- |
| 16 GB | 7B – 8B | `qwen2.5-coder:7b` | `16k – 32k` (`KV_CACHE_TYPE=q8_0`) |
| 24 GB | 14B | `qwen2.5-coder:14b` | `32k` (`KV_CACHE_TYPE=q8_0` if memory is tight) |
| 32 GB – 48 GB | 27B – 32B | `qwen3.8:27b` | `32k` with `KV_CACHE_TYPE=q8_0` (32 GB); `64k` (48 GB) |
| 64 GB – 96 GB | 27B – 35B (dense or sparse MoE) | `qwen3.8:27b` or `qwen4:35b-a3b` | `64k – 128k` (`f16`); `qwen4:35b-a3b` (~28 GB at `2 × 128k`) supports `OLLAMA_NUM_PARALLEL=2` |
| 128 GB+ | 125B+ sparse MoE (MLX-accelerated) | `qwen3.8-flash-next:125b-mlx` | `64k – 128k+` (supports up to `256k`; ~78 GB at `2 × 128k`, fits `OLLAMA_NUM_PARALLEL=2`) |

> [!TIP]
> **Running >75% RAM models on 64 GB – 512 GB Macs:** macOS caps Metal GPU wired memory at ~75% of RAM by default (~96 GB on a 128 GB Mac). See [`docs/APPLE_SILICON_MEMORY.md`](./docs/APPLE_SILICON_MEMORY.md) for safe per-Mac `iogpu.wired_limit_mb` sizing (accounting for the 8 GB Podman VM), `LaunchDaemon` persistence, and reset commands.

If macOS begins swapping under heavy context usage, lower the context length, enable `KV_CACHE_TYPE=q8_0`, or choose a smaller quantization/model.

> [!IMPORTANT]
> Ollama defaults to a **4096-token context window**, even when a model supports 32k–256k tokens. `pi`'s system prompt, tool definitions, and multi-turn conversation history quickly exceed 4096 tokens, causing truncated replies or broken tool calls (`truncated = 1`). Configure this on macOS before running `pi`.

### 1. Set Context Length in `Ollama.app` (Recommended)

1. Click the **Ollama** icon in the macOS menu bar → **Settings**.
2. Set the **Context length** slider (for example, `32k`, `64k`, or `128k`). `Ollama.app` persists this across restarts and reboots automatically.

Pick a value your model supports (`ollama show <model> | grep -i context`) — setting the slider above the model's trained maximum reserves extra memory without adding usable context.

### 2. Apply Flash Attention, KV Cache & Keep-Alive

The Makefile wraps [`scripts/ollama-host.sh`](./scripts/ollama-host.sh) to configure `Ollama.app` via `launchctl` and restart it cleanly (use `make restart-ollama` rather than manual `killall`, which can trigger [LaunchServices `error -600`](#open--a-ollama-fails-with-error--600)):

```bash
make ollama-config    # apply flash attention / KV cache / 30m keep-alive, clear stale context overrides, restart Ollama.app
make ollama-persist   # optional: install a LaunchAgent so memory settings survive macOS reboots
make ollama-status    # inspect active launchctl settings and loaded model context (ollama ps)
```

| Variable | Default | Ollama Env Var | Description |
| :--- | :--- | :--- | :--- |
| `CONTEXT_LENGTH` | *(empty)* | `OLLAMA_CONTEXT_LENGTH` | Empty defers to the **Ollama.app Settings slider** (and clears old `launchctl` overrides). Set a token count only if you want `launchctl` to override the app slider. |
| `FLASH_ATTENTION` | `1` | `OLLAMA_FLASH_ATTENTION` | Faster, lower-memory attention on Apple Silicon (required for quantized KV caches). |
| `KV_CACHE_TYPE` | `f16` | `OLLAMA_KV_CACHE_TYPE` | KV cache precision: `f16` (full), `q8_0` (~50% KV memory, minimal quality impact), or `q4_0` (~25% KV memory). |
| `KEEP_ALIVE` | `30m` | `OLLAMA_KEEP_ALIVE` | How long Ollama keeps a model loaded in RAM after the last request (`10m`, `30m`, `1h`, `-1` for forever, or empty for Ollama's `5m` default). |

Examples:

```bash
# Halve KV cache memory usage and persist across reboots
make ollama-config KV_CACHE_TYPE=q8_0
make ollama-persist KV_CACHE_TYPE=q8_0

# Keep the model loaded in memory for 1 hour (or -1 for forever)
make ollama-config KEEP_ALIVE=1h
make ollama-persist KEEP_ALIVE=1h

# Optional: override context length via launchctl instead of the Ollama.app slider
# (avoid mixing both methods; run 'make ollama-config' with CONTEXT_LENGTH unset to return control to the slider)
make ollama-config CONTEXT_LENGTH=131072
make ollama-persist CONTEXT_LENGTH=131072
```

After sending a prompt, run `make ollama-status` to check `ollama ps` — `CONTEXT` confirms the active context window, `SIZE` shows total memory use, and `UNTIL` confirms the active `KEEP_ALIVE` timer.

### 3. When to Use Subagents & Parallel Slots (`OLLAMA_NUM_PARALLEL`)

`npm:pi-subagents` is pre-installed (`scout`, `worker`, `reviewer`, `researcher`, `oracle`), though models rarely invoke it unprompted—ask explicitly when you want delegation (e.g., *"use two parallel scouts to..."* or *"run a reviewer subagent on the diff"*).

Because all subagents share **one** local Apple Silicon GPU and each child starts a fresh context (re-prefilling system/tool prompts before summarizing back to the parent), subagents behave differently locally than on cloud APIs:

- **Skip subagents (single-agent `pi` is faster)** for:
  - Direct Q&A or short tasks where writing the answer *is* the whole job (delegation can take 2–3× longer because of extra prompt-prefill and synthesis turns).
  - Routine coding across a handful of files (`pi-lens` and `context-mode` already catch LSP/lint errors inline and keep large test logs out of your prompt without extra LLM calls).
- **Use subagents** when a child **reads a lot and returns a little**, or needs **context isolation**:
  - **Codebase reconnaissance (`scout`):** Search and read 20+ files in a large repo and return a 10-line summary, keeping raw file contents out of your main session's context window so later turns stay fast.
  - **Unbiased final review (`reviewer`):** Audit `git diff` against requirements in a clean context free of the author session's confirmation bias.
  - **Independent parallel slices (`OLLAMA_NUM_PARALLEL=2`):** Fan out two `scout`s, `reviewer`s, or isolated package `worker`s where one lane can run CPU-bound tests (`go test`, `cargo test`) while the other uses the GPU.

**Configuring parallel Ollama slots:** `OLLAMA_NUM_PARALLEL` is a server-wide `Ollama.app` startup variable. Model weights are loaded only **once** and shared across slots—only the KV cache multiplies (`CONTEXT` in `ollama ps` shows `context_length × num_parallel`), which stays compact on hybrid-attention models (`~28 GB` for `qwen4:35b-a3b` and `~78 GB` for `qwen3.8-flash-next:125b-mlx` at `2 × 128k`). Set it via `launchctl setenv` (active for your current macOS login session) rather than shell `export`:

```bash
# Enable 2 parallel slots (sweet spot on 64–128 GB+ Macs; 3+ slots hit diminishing GPU bandwidth returns)
launchctl setenv OLLAMA_NUM_PARALLEL 2
make restart-ollama

# Pin to 1 slot if memory is tight on your Mac + model combination
launchctl setenv OLLAMA_NUM_PARALLEL 1
make restart-ollama

# Inspect the active setting and total allocated context
launchctl getenv OLLAMA_NUM_PARALLEL
ollama ps
```

---

## Security, Persistence & Cleanup

### Security Controls

| Control | Implementation |
| :--- | :--- |
| **Single shared host directory** | Only `HOST_DIR` (`~/pi-workspace` by default) is bind-mounted into `/workspace`. Your macOS home directory, `~/.ssh`, credentials, and other repositories are not mounted. |
| **Repo-exposure guard** | `make check` / `make run` warns automatically if this repository is located inside `HOST_DIR`. |
| **Unprivileged user & UID mapping** | Runs as non-root user `pi` (`UID 1000`). On rootless Podman machines, `--userns=keep-id` maps your macOS user to `pi` so files created in `~/pi-workspace` belong to you. |
| **Hardened container privileges** | `--cap-drop=ALL` drops all Linux kernel capabilities; `--security-opt=no-new-privileges` blocks setuid/setgid privilege elevation. |
| **Ephemeral root filesystem** | `--rm` destroys the container on exit; only mounted volumes and `/workspace` survive. |
| **Outbound network access** | **Enabled** so the agent can fetch public `go`, `cargo`, `npm`, and `pip` packages during tasks. |

> [!WARNING]
> Anything inside `HOST_DIR` (`~/pi-workspace`) can be read, modified, or deleted by the agent. Only place files or scratch projects in `HOST_DIR` that you intend to expose to `pi`.

### What Persists Between Runs

| Data | Location | Persists? |
| :--- | :--- | :--- |
| Workspace files in `/workspace` | `~/pi-workspace` (`HOST_DIR`) on your Mac | **Yes** |
| `pi` conversation / session history | `pi-dev-sessions` Podman volume | **Yes** (`make clean-state`) |
| Go module, build & `golangci-lint` caches | `pi-dev-go-cache` Podman volume | **Yes** (`make clean-go-cache`) |
| Cargo registry/git & `sccache` build cache | `pi-dev-cargo-cache` Podman volume | **Yes** (`make clean-cargo-cache`) |
| `elan`, Lean 4 toolchain & shared Mathlib | `pi-dev-lean` Podman volume | **Yes** (`make clean-lean`) |
| `settings.json` / `models.json` | Baked into image; entrypoint injects `MODEL` & `OLLAMA_URL` | Reset each run |
| Ad-hoc agent installs (`pip`, `npm`, `go install`, `cargo install`) | Ephemeral container filesystem | **No** |

To customize `pi` defaults permanently (timeouts, packages, preferences), edit [`config/settings.json`](./config/settings.json) or [`config/models.json`](./config/models.json) and run `make build`.

**Pre-installed `pi.dev` extensions:**
- `npm:@monroewilliams/pi-local` — routes requests cleanly to your local Ollama endpoint
- `npm:@therynamo/pi-agent-time` — shows per-turn and cumulative response durations in the status bar
- `npm:pi-token-speed` — shows live tokens-per-second (TPS) and Time-to-First-Token (TTFT) while streaming
- `npm:pi-lens` — runs LSP servers (`gopls`, `rust-analyzer`, etc.) and linters automatically on `write`/`edit`, returning diagnostics on the same turn
- `npm:pi-subagents` — enables subagent delegation and multi-agent workflows to keep exploration/review outputs out of the primary context window
- `npm:context-mode` — indexes large command and tool outputs with local SQLite FTS5 search instead of flooding the context window

### Resetting State & Full Cleanup

```bash
# Clear saved pi.dev chat sessions only
make clean-state

# Full project reset (remove image, all Podman volumes, workspace files, and persisted launchctl config)
make clean clean-state clean-go-cache clean-cargo-cache clean-lean
rm -rf ~/pi-workspace
make ollama-unpersist
launchctl unsetenv OLLAMA_CONTEXT_LENGTH OLLAMA_FLASH_ATTENTION OLLAMA_KV_CACHE_TYPE OLLAMA_KEEP_ALIVE OLLAMA_NUM_PARALLEL
make restart-ollama
```

---

## Toolchains

Beyond Node.js 24, Python 3 (`pip`, `venv`), Git, `jq`, `ripgrep`, `fd`, and `build-essential`, the environment includes dedicated language toolchains:

### Go

Pre-installed from `go.dev` (pinned to **1.27.3** with SHA-256 verification) alongside standard developer tools in root-owned `/opt/go-tools/bin`:

| Tool | Purpose |
| :--- | :--- |
| `go` | Compiler, `go test`, `go mod`, `go vet`, `gofmt` |
| `gopls` | Official Go language server |
| `dlv` | Delve debugger (`dlv debug`, `dlv test`; note `dlv attach` to external PIDs is blocked by `--cap-drop=ALL`) |
| `golangci-lint` & `staticcheck` | Meta-linter suite and static analysis |
| `goimports` & `gofumpt` | Import management and strict code formatting |
| `govulncheck` | Scans dependencies against the Go vulnerability database |
| `gotests` & `mockgen` | Table-driven unit test and interface mock generators |

- **Caching:** `GOMODCACHE`, `GOCACHE`, and `GOLANGCI_LINT_CACHE` persist in `pi-dev-go-cache` (`make clean-go-cache` to clear). Public modules only (no SSH keys or GitHub tokens are mounted).
- **Upgrading:** Run `make rebuild` to refresh Go tools to latest releases, or `make build GO_VERSION=1.27.4` (verified against Google's `.sha256` endpoint) to override the Go release. Newer `go.mod` toolchains also auto-download via `GOTOOLCHAIN=auto`.

### Lean 4 & Mathlib

Lean 4 and [Mathlib](https://github.com/leanprover-community/mathlib4) live in the persistent `pi-dev-lean` volume (`/home/pi/.lean`, ~7 GB) rather than inside the container image so `make build` and `make rebuild` stay fast and lightweight.

**One-time setup** (requires an 8 GB+ Podman machine — see [Prerequisites](#2-podman--linux-vm-8-gb-ram)):

```bash
make build
make lean-setup   # installs elan, Lean 4, and prebuilt Mathlib (~1.5 GB download), then runs a smoke test
make version      # confirms the installed Lean version
```

**Verifying proofs:**
- **Inside `pi`:** [`config/AGENTS.md`](./config/AGENTS.md) instructs the agent to write standalone `.lean` files in `/workspace` (starting with `import Mathlib`) and run `lean-check <file.lean>`.
- **From macOS:** `make lean-check FILE=my_proof.lean` (path relative to `HOST_DIR`).

`lean-check` compiles against the shared Mathlib project (`lake env lean`) and passes **only** with zero errors and zero `sorry` declarations (pass `lean-check --allow-sorry` inside the container when drafting partial proofs). Update anytime with `make lean-update`, or reclaim ~7 GB with `make clean-lean`.

### Optional Rust

Disabled by default (`WITH_RUST=0`) to keep default builds compact. Build with `WITH_RUST=1` (~1.2 GB added) to install `rustup` (`--profile minimal` to skip ~450 MB of offline HTML docs) plus standard Rust developer tools:

```bash
make build WITH_RUST=1
make build WITH_RUST=1 RUST_VERSION=1.85.0   # optional: pin a specific release instead of 'stable'
make version                                 # confirms rustc, cargo, clippy, rustfmt, rust-analyzer, and rust tools
```

| Tool / Package | Purpose |
| :--- | :--- |
| `rustc` & `cargo` | Rust compiler, package manager, `cargo test`, `cargo check` |
| `clippy` & `rustfmt` | Official Rust linter (`cargo clippy`) and formatter (`cargo fmt`) |
| `rust-analyzer` + `rust-src` | Official Rust LSP server and standard library sources |
| `cargo-nextest` | Fast Rust test runner (`cargo nextest`, root-owned in `/opt/rust-tools/bin`) |
| `cargo-audit` | Scans `Cargo.lock` against the RustSec advisory database (`cargo audit`) |
| `sccache` | Shared compiler cache enabled automatically via `RUSTC_WRAPPER=sccache` |
| `pkg-config` & `libssl-dev` | Headers and metadata for crates linking OpenSSL / system C libraries |

- **Caching:** `CARGO_HOME` (`/home/pi/.cache/cargo`) and `SCCACHE_DIR` (`/home/pi/.cache/cargo/sccache`) persist in `pi-dev-cargo-cache` (`make clean-cargo-cache` to clear), while `CARGO_INSTALL_ROOT=/home/pi/.cargo` keeps ad-hoc `cargo install` binaries ephemeral.
- **Upgrading:** Run `make rebuild WITH_RUST=1` to pull the newest `stable` toolchain and latest `cargo-nextest`, `cargo-audit`, and `sccache` releases.

### Optional LaTeX

Disabled by default (`WITH_LATEX=0`). Enable with `WITH_LATEX=1` (combinable with `WITH_RUST=1`) when authoring `.tex` papers, bibliographies, or TikZ diagrams in `/workspace`:

```bash
make build WITH_LATEX=1
make version   # confirms pdflatex and latexmk versions
```

Includes `pdflatex`, `xelatex`, `lualatex`, `latexmk`, `biber` + `texlive-bibtex-extra`, `texlive-latex-recommended` & `texlive-latex-extra`, `texlive-fonts-recommended` & `lmodern`, and `texlive-science` & `texlive-pictures` (`tikz` / `pgfplots`).

---

## Reference: Make Targets & Variables

### Make Targets

| Target | Description |
| :--- | :--- |
| `make help` | Show available targets and active configuration values (default target). |
| `make pull` | Download `MODEL` onto host Ollama (`make pull MODEL=...`). |
| `make build` | Build `localhost/pi-dev:latest` (pass `WITH_RUST=1` and/or `WITH_LATEX=1` for optional toolchains). |
| `make rebuild` | Rebuild without cache and pull a fresh base image (refreshes `pi.dev`, Go, and Rust releases). |
| `make run` | Start `pi` in a fresh container (`HOST_DIR` mounted at `/workspace`). Builds image first if missing. |
| `make shell` | Open an interactive `bash` shell in a fresh container with the same mounts and security flags. |
| `make models` | List models available on host Ollama as seen from inside the container. |
| `make check` | Verify Podman VM status, `HOST_DIR`, `Ollama.app` installation, container connectivity, and `MODEL`. |
| `make version` | Display `pi`, Node.js, Python, Git, Go, optional Rust/LaTeX, and Lean versions in the image. |
| `make lean-setup` | One-time install of `elan`, Lean 4, and prebuilt Mathlib into `pi-dev-lean` (~7 GB). |
| `make lean-update` | Update the shared Lean environment to the latest Mathlib release. |
| `make lean-check FILE=proof.lean` | Verify a `.lean` proof inside `HOST_DIR` against Mathlib (rejects `sorry`). |
| `make ollama-config` | Apply `FLASH_ATTENTION`, `KV_CACHE_TYPE`, `KEEP_ALIVE` (and optional `CONTEXT_LENGTH`) via `launchctl` and restart `Ollama.app`. |
| `make restart-ollama` | Cleanly quit and relaunch `Ollama.app` (avoids LaunchServices `error -600`). |
| `make ollama-persist` | Install a macOS LaunchAgent so host Ollama settings survive reboots. |
| `make ollama-unpersist` | Remove the LaunchAgent installed by `make ollama-persist`. |
| `make ollama-status` | Show `Ollama.app` status, `launchctl` variables, persistence state, and `ollama ps`. |
| `make clean` | Delete the `localhost/pi-dev:latest` container image. |
| `make clean-state` | Delete the `pi-dev-sessions` conversation history volume. |
| `make clean-go-cache` | Delete the `pi-dev-go-cache` Go module and build cache volume. |
| `make clean-cargo-cache` | Delete the `pi-dev-cargo-cache` Cargo registry/git and `sccache` volume. |
| `make clean-lean` | Delete the `pi-dev-lean` Lean 4 / Mathlib volume. |

### Configuration Variables

Override any variable on the command line (e.g., `make run MODEL=qwen2.5-coder:14b HOST_DIR=~/scratch`):

| Variable | Default | Description |
| :--- | :--- | :--- |
| `MODEL` | `qwen3.8:27b` | Ollama model tag used by `pi` and `make pull`. |
| `HOST_DIR` | `$(HOME)/pi-workspace` | Host directory bind-mounted at `/workspace` (auto-created if missing). |
| `PROMPT` | *(empty)* | Optional initial prompt passed directly to `pi` on `make run`. |
| `WITH_RUST` | `0` | Set to `1` on `make build` / `make rebuild` to include the Rust toolchain. |
| `WITH_LATEX` | `0` | Set to `1` on `make build` / `make rebuild` to include TeX Live (LaTeX). |
| `RUST_VERSION` | `stable` | Rust toolchain installed via `rustup` when `WITH_RUST=1`. |
| `GO_VERSION` | *(pinned in `Dockerfile`: `1.27.3`)* | Override Go version at build time (`make build GO_VERSION=1.27.4`). |
| `FILE` | *(empty)* | Proof path (relative to `HOST_DIR`) checked by `make lean-check`. |
| `CONTEXT_LENGTH` | *(empty)* | Optional `launchctl` context override (`ollama-*` targets); empty uses the `Ollama.app` slider. |
| `FLASH_ATTENTION` | `1` | Host Ollama Flash Attention flag (`ollama-*` targets). |
| `KV_CACHE_TYPE` | `f16` | Host Ollama KV cache precision: `f16`, `q8_0`, or `q4_0` (`ollama-*` targets). |
| `KEEP_ALIVE` | `30m` | Host Ollama model keep-alive duration in memory, e.g. `30m`, `1h`, `-1` (`ollama-*` targets). |

<details>
<summary><strong>Advanced & Internal Variables</strong> (ports, image tag, UIDs, volume names & mount paths)</summary>

| Variable | Default | Description |
| :--- | :--- | :--- |
| `OLLAMA_PORT` | `11434` | Host Ollama listening port. |
| `OLLAMA_URL` | `http://host.containers.internal:11434` | Ollama endpoint as reached from inside the container. |
| `IMAGE` | `localhost/pi-dev:latest` | Container image name and tag. |
| `ENGINE` | `podman` | Container runtime CLI (`podman` is the tested target). |
| `PI_UID` / `PI_GID` | `1000` | UID and GID of the unprivileged `pi` user inside the container. |
| `STATE_VOLUME` | `pi-dev-sessions` | Named volume storing `pi` session history across runs. |
| `STATE_PATH` | `/home/pi/.pi/agent/sessions` | Container mount point for `STATE_VOLUME`. |
| `GO_CACHE_VOLUME` | `pi-dev-go-cache` | Named volume persisting Go module, build, and `golangci-lint` caches. |
| `GO_CACHE_PATH` | `/home/pi/.cache/go` | Container mount point for `GO_CACHE_VOLUME`. |
| `CARGO_CACHE_VOLUME` | `pi-dev-cargo-cache` | Named volume persisting Cargo registry/git downloads and `sccache` artifacts. |
| `CARGO_CACHE_PATH` | `/home/pi/.cache/cargo` | Container mount point for `CARGO_CACHE_VOLUME`. |
| `LEAN_VOLUME` | `pi-dev-lean` | Named volume holding `elan`, Lean 4, and prebuilt Mathlib. |
| `LEAN_PATH` | `/home/pi/.lean` | Container mount point for `LEAN_VOLUME`. |
| `LEAN_MIN_MEM_MB` | `8192` | Podman VM memory threshold (MB) below which `lean-setup` / `lean-update` warn. |

</details>

---

## Troubleshooting

### `make check`: container cannot reach Ollama

Podman routes `host.containers.internal` to macOS `localhost:11434`. If connectivity fails:

1. Verify Ollama is responding on macOS: `curl http://localhost:11434/api/version`.
2. Verify the Podman VM is running: `podman machine list`.
3. As a last resort, bind Ollama to all interfaces:
   ```bash
   launchctl setenv OLLAMA_HOST 0.0.0.0:11434
   make restart-ollama
   ```
   > [!CAUTION]
   > Binding to `0.0.0.0` exposes Ollama on your local network. Revert with `launchctl unsetenv OLLAMA_HOST && make restart-ollama`.

### Warning about Homebrew CLI-only `ollama` formula

If you ran `brew install ollama` instead of installing `Ollama.app`, `launchctl` GUI variables and `open -a Ollama` will not control the `brew services` daemon. Switch to `Ollama.app` (downloaded models in `~/.ollama` are preserved):

```bash
brew services stop ollama 2>/dev/null || true
brew uninstall ollama
brew install --cask ollama-app
open -a Ollama
```

### Error: `keep-id is only supported in rootless mode`

The Makefile detects rootless vs. rootful Podman machines automatically. If detection is overridden on a rootful machine, disable namespace mapping with `make run USERNS=`.

### `pi` reports "Warning: No models available"

Run `make models` to inspect downloaded tags (or `make pull` for the default model), and ensure `MODEL` includes the exact tag (e.g., `MODEL=qwen3.8:27b`, not `MODEL=qwen3.8`).

### Replies stop early or tool calls fail (`truncated`)

Host Ollama is still using its default 4096-token context window. Raise **Settings → Context length** in `Ollama.app` (see [Set Context Length](#1-set-context-length-in-ollamaapp-recommended)), run `make ollama-config` to clear any stale `launchctl` override, and confirm the `CONTEXT` column via `make ollama-status`.

### `open -a Ollama` fails with `error -600`

`killall Ollama` returns before `Ollama.app` finishes exiting, causing LaunchServices `error -600` on immediate relaunch. Always use `make restart-ollama`, which waits for all `Ollama` processes to terminate before reopening the app.

### Persisted settings don't apply immediately after a macOS reboot

If `Ollama.app` is set to launch at login, macOS may start it before the LaunchAgent runs `launchctl setenv`. Either run `make restart-ollama` once after logging in or disable `Ollama.app`'s start-at-login toggle.

---

## Repository Structure

```text
pi-ollama-mac/
├── README.md              # Setup guide, model sizing, security, toolchains, reference
├── LICENSE                # Apache License 2.0
├── Dockerfile             # Node 24 + pi.dev + extensions + Go + Lean helpers + optional Rust/LaTeX
├── Makefile               # pull / build / run / shell / models / check / lean-* / ollama-* / clean-*
├── entrypoint.sh          # Configures pi for host Ollama + MODEL, enables sccache if present, runs checks
├── .containerignore       # Excludes docs, Makefile, and host scripts from build context
├── .gitignore             # Ignores macOS metadata, logs, and optional local workspace
├── config/
│   ├── settings.json      # Clean pi.dev settings template (baked into the image)
│   ├── models.json        # Ollama OpenAI-compatible provider template
│   └── AGENTS.md          # Container environment notes for the agent (workspace & Lean)
├── docs/
│   └── APPLE_SILICON_MEMORY.md  # Advanced Apple Silicon GPU wired-memory sizing & LaunchDaemon guide
├── lean/
│   ├── lean-setup         # Installs elan, Lean 4, and prebuilt Mathlib into pi-dev-lean volume
│   └── lean-check         # Verifies standalone .lean proofs against Mathlib (rejects sorry)
└── scripts/
    └── ollama-host.sh     # Host macOS helper for Ollama.app config, restart, status, and pull
```

---

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
