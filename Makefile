# ==============================================================================
# Makefile: pi.dev in a Podman container on macOS, using host Ollama
# ==============================================================================

SHELL := /bin/bash

ROOT_DIR      := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
comma         := ,

# Configuration (override on the command line, e.g. make run MODEL=qwen3.8:14b)
ENGINE        ?= podman
IMAGE         ?= localhost/pi-dev:latest
MODEL         ?= qwen3.8:27b
HOST_DIR      ?= $(HOME)/pi-workspace
HOST_DIR_ABS   = $(abspath $(patsubst ~%,$(HOME)%,$(HOST_DIR)))
OLLAMA_PORT   ?= 11434
OLLAMA_URL    ?= http://host.containers.internal:$(OLLAMA_PORT)
STATE_VOLUME  ?= pi-dev-sessions
STATE_PATH    ?= /home/pi/.pi/agent/sessions
PI_UID        ?= 1000
PI_GID        ?= 1000
PROMPT        ?=
WITH_LATEX    ?= 0
WITH_RUST     ?= 0

# Go: module/build caches persist in a named volume between runs.
# GO_VERSION is empty by default (uses the version pinned in the Dockerfile).
# Setting it clears the pinned checksums so the build verifies against the
# official .sha256 file for that release instead.
GO_CACHE_VOLUME ?= pi-dev-go-cache
GO_CACHE_PATH   ?= /home/pi/.cache/go
GO_VERSION      ?=
GO_BUILD_ARGS    = $(if $(GO_VERSION),--build-arg GO_VERSION=$(GO_VERSION) --build-arg GO_SHA256_AMD64= --build-arg GO_SHA256_ARM64=,)

# Rust (optional: enable with WITH_RUST=1 on build/rebuild): Cargo registry/git
# downloads and sccache compilation cache persist in a named volume between runs.
CARGO_CACHE_VOLUME ?= pi-dev-cargo-cache
CARGO_CACHE_PATH   ?= /home/pi/.cache/cargo
RUST_VERSION       ?= stable

# Lean: elan, the Lean toolchain and one shared prebuilt Mathlib project live in
# a named volume (installed with make lean-setup). FILE is used by make lean-check.
LEAN_VOLUME     ?= pi-dev-lean
LEAN_PATH       ?= /home/pi/.lean
LEAN_MIN_MEM_MB ?= 8192
FILE            ?=

# Host Ollama tuning (applied on the Mac via launchctl; see make ollama-config).
# CONTEXT_LENGTH is empty by default so the Ollama app's Settings slider decides
# the context window; set it (e.g. CONTEXT_LENGTH=131072) to override via launchctl.
CONTEXT_LENGTH  ?=
FLASH_ATTENTION ?= 1
KV_CACHE_TYPE   ?= f16
KEEP_ALIVE      ?= 30m
OLLAMA_HOST_ENV  = CONTEXT_LENGTH="$(CONTEXT_LENGTH)" FLASH_ATTENTION="$(FLASH_ATTENTION)" KV_CACHE_TYPE="$(KV_CACHE_TYPE)" KEEP_ALIVE="$(KEEP_ALIVE)" OLLAMA_PORT="$(OLLAMA_PORT)"
OLLAMA_HELPER    = $(OLLAMA_HOST_ENV) "$(ROOT_DIR)/scripts/ollama-host.sh"

# Rootless Podman: map your Mac user to the container's "pi" user so files in
# HOST_DIR are owned by you. Rootful machines don't support keep-id; skip it there.
ROOTLESS      ?= $(shell $(ENGINE) info --format '{{.Host.Security.Rootless}}' 2>/dev/null | grep -E '^(true|false)$$')
USERNS        ?= $(if $(filter true,$(ROOTLESS)),--userns=keep-id:uid=$(PI_UID)$(comma)gid=$(PI_GID),)
TTY_FLAGS      = $(shell [ -t 0 ] && [ -t 1 ] && echo -it)

BASE_RUN_FLAGS = \
	$(USERNS) \
	--cap-drop=ALL \
	--security-opt=no-new-privileges \
	-v "$(HOST_DIR_ABS):/workspace" \
	-v "$(STATE_VOLUME):$(STATE_PATH):U" \
	-v "$(GO_CACHE_VOLUME):$(GO_CACHE_PATH):U" \
	-v "$(CARGO_CACHE_VOLUME):$(CARGO_CACHE_PATH):U" \
	-v "$(LEAN_VOLUME):$(LEAN_PATH):U" \
	-w /workspace \
	-e MODEL="$(MODEL)" \
	-e OLLAMA_URL="$(OLLAMA_URL)"

RUN_FLAGS       = --rm -it $(BASE_RUN_FLAGS)
BATCH_RUN_FLAGS = --rm $(TTY_FLAGS) $(BASE_RUN_FLAGS)

# Color formatting
CYAN   := \033[36m
GREEN  := \033[32m
YELLOW := \033[33m
RED    := \033[31m
RESET  := \033[0m

.DEFAULT_GOAL := help
.PHONY: help pull build rebuild image run shell models check check-engine check-dir check-ollama version \
	clean clean-state clean-go-cache clean-cargo-cache \
	lean-setup lean-update lean-check clean-lean check-lean-mem \
	ollama-config restart-ollama ollama-persist ollama-unpersist ollama-status

## help: Show this help message
help:
	@echo -e "$(CYAN)pi.dev container (macOS + Podman + host Ollama)$(RESET)"
	@echo ""
	@echo "Usage:"
	@echo "  make <target> [MODEL=<ollama-model>] [HOST_DIR=<path>] [PROMPT=\"...\"] [WITH_LATEX=1] [WITH_RUST=1]"
	@echo ""
	@echo "Current settings:"
	@echo "  MODEL=$(MODEL)"
	@echo "  HOST_DIR=$(HOST_DIR_ABS) -> /workspace"
	@echo "  OLLAMA_URL=$(OLLAMA_URL)"
	@echo "  WITH_LATEX=$(WITH_LATEX) WITH_RUST=$(WITH_RUST) (RUST_VERSION=$(RUST_VERSION))"
	@echo "  CONTEXT_LENGTH=$(if $(CONTEXT_LENGTH),$(CONTEXT_LENGTH),<Ollama app setting>) FLASH_ATTENTION=$(FLASH_ATTENTION) KV_CACHE_TYPE=$(KV_CACHE_TYPE) KEEP_ALIVE=$(if $(KEEP_ALIVE),$(KEEP_ALIVE),<Ollama 5m default>)"
	@echo ""
	@echo "Targets:"
	@awk '/^## / { sub(/^## /, ""); sep = index($$0, ": "); printf "  %-18s %s\n", substr($$0, 1, sep - 1), substr($$0, sep + 2) }' $(MAKEFILE_LIST)

## pull: Download MODEL on host Ollama (e.g. make pull MODEL=qwen3.8:27b)
pull:
	@$(OLLAMA_HELPER) pull "$(MODEL)"

# Pre-populate rootless Podman's --userns=keep-id UID-mapped image layer cache at
# the end of build/rebuild so even the first 'make run' starts in ~1s instead of
# paying a one-time ~10s layer-mapping pause interactively.
define warm_userns
	@if [ -n "$(USERNS)" ]; then \
		echo -e "$(CYAN)Warming rootless userns layer cache...$(RESET)"; \
		$(ENGINE) run --rm $(USERNS) -e SKIP_OLLAMA_CHECK=1 $(IMAGE) true >/dev/null 2>&1 || true; \
	fi
endef

## build: Build the pi.dev container image (pass WITH_LATEX=1 and/or WITH_RUST=1)
build: check-engine
	@echo -e "$(CYAN)Building $(IMAGE) (WITH_LATEX=$(WITH_LATEX), WITH_RUST=$(WITH_RUST))...$(RESET)"
	@$(ENGINE) build \
		--build-arg PI_UID=$(PI_UID) \
		--build-arg PI_GID=$(PI_GID) \
		--build-arg WITH_LATEX=$(WITH_LATEX) \
		--build-arg WITH_RUST=$(WITH_RUST) \
		--build-arg RUST_VERSION=$(RUST_VERSION) \
		$(GO_BUILD_ARGS) \
		-t $(IMAGE) -f "$(ROOT_DIR)/Dockerfile" "$(ROOT_DIR)"
	$(warm_userns)
	@echo -e "$(GREEN)Image $(IMAGE) built.$(RESET)"

## rebuild: Rebuild the image from scratch (picks up new pi.dev, Go, and Rust releases)
rebuild: check-engine
	@echo -e "$(CYAN)Rebuilding $(IMAGE) without cache (WITH_LATEX=$(WITH_LATEX), WITH_RUST=$(WITH_RUST))...$(RESET)"
	@$(ENGINE) build --no-cache --pull \
		--build-arg PI_UID=$(PI_UID) \
		--build-arg PI_GID=$(PI_GID) \
		--build-arg WITH_LATEX=$(WITH_LATEX) \
		--build-arg WITH_RUST=$(WITH_RUST) \
		--build-arg RUST_VERSION=$(RUST_VERSION) \
		$(GO_BUILD_ARGS) \
		-t $(IMAGE) -f "$(ROOT_DIR)/Dockerfile" "$(ROOT_DIR)"
	$(warm_userns)
	@echo -e "$(GREEN)Image $(IMAGE) rebuilt.$(RESET)"

# Build the image only if it doesn't exist yet
image: check-engine
	@$(ENGINE) image exists $(IMAGE) || $(MAKE) --no-print-directory build

## run: Start a pi session in a fresh container (HOST_DIR mounted at /workspace)
run: image check-dir
	@$(ENGINE) run $(RUN_FLAGS) $(IMAGE) pi $(if $(PROMPT),"$(PROMPT)",)

## shell: Open a bash shell in a fresh container (same mounts and security flags)
shell: image check-dir
	@$(ENGINE) run $(RUN_FLAGS) $(IMAGE) bash

## models: List models available on host Ollama (as seen from the container)
models: image
	@$(ENGINE) run --rm -e SKIP_OLLAMA_CHECK=1 -e OLLAMA_URL="$(OLLAMA_URL)" $(IMAGE) \
		bash -c 'curl -fsS --max-time 5 "$$OLLAMA_URL/api/tags" | jq -r ".models[].name"' \
		|| { echo -e "$(RED)Could not reach Ollama at $(OLLAMA_URL). Run 'make check'.$(RESET)"; exit 1; }

## check: Diagnose Podman, HOST_DIR, Ollama installation/connectivity, and MODEL
check: check-engine check-dir check-ollama
	@echo -e "$(GREEN)All checks passed. Run 'make run' to start pi.$(RESET)"

check-engine:
	@command -v $(ENGINE) >/dev/null || { \
		echo -e "$(RED)Error: '$(ENGINE)' not found. Install Podman ('brew install podman' or Podman Desktop) — see README.md.$(RESET)"; \
		exit 1; \
	}
	@if ! $(ENGINE) info >/dev/null 2>&1; then \
		if [ "$$($(ENGINE) machine list --format '{{.Name}}' 2>/dev/null | wc -l | tr -d ' ')" = "0" ]; then \
			echo -e "$(RED)Error: No Podman machine exists yet. Initialize and start one:$(RESET)"; \
			echo "  podman machine init --memory $(LEAN_MIN_MEM_MB) && podman machine start"; \
		else \
			echo -e "$(RED)Error: Cannot connect to Podman. Start the Podman machine:$(RESET)"; \
			echo "  podman machine start"; \
		fi; \
		exit 1; \
	fi
	@echo -e "$(GREEN)✓$(RESET) $(ENGINE) is running (rootless=$(ROOTLESS))"

check-dir:
	@if [ ! -d "$(HOST_DIR_ABS)" ]; then \
		mkdir -p "$(HOST_DIR_ABS)" || { echo -e "$(RED)Error: could not create $(HOST_DIR_ABS)$(RESET)"; exit 1; }; \
		echo -e "$(GREEN)✓$(RESET) Created shared workspace $(HOST_DIR_ABS) (-> /workspace)"; \
	else \
		echo -e "$(GREEN)✓$(RESET) $(HOST_DIR_ABS) will be mounted at /workspace"; \
	fi; \
	host_real="$$(cd "$(HOST_DIR_ABS)" && pwd -P)"; \
	repo_real="$$(cd "$(ROOT_DIR)" && pwd -P)"; \
	case "$$repo_real/" in \
		"$${host_real%/}/"*) \
			echo -e "$(YELLOW)Warning: This repository ($$repo_real) is inside HOST_DIR ($$host_real).$(RESET)" >&2; \
			echo -e "$(YELLOW)         Files in this repo will be exposed to the container agent at /workspace!$(RESET)" >&2; \
			echo -e "$(YELLOW)         Use a separate folder (default: ~/pi-workspace) to keep repositories isolated.$(RESET)" >&2; \
			;; \
	esac

check-ollama: image
	@$(OLLAMA_HELPER) check-install
	@curl -fsS --max-time 5 http://localhost:$(OLLAMA_PORT)/api/version >/dev/null \
		&& echo -e "$(GREEN)✓$(RESET) Ollama is running on the Mac (localhost:$(OLLAMA_PORT))" \
		|| { echo -e "$(RED)Error: Ollama is not responding on localhost:$(OLLAMA_PORT). Start Ollama.app (or run 'make restart-ollama').$(RESET)"; exit 1; }
	@$(ENGINE) run --rm -e SKIP_OLLAMA_CHECK=1 $(IMAGE) \
		curl -fsS --max-time 5 "$(OLLAMA_URL)/api/version" >/dev/null \
		&& echo -e "$(GREEN)✓$(RESET) Container can reach Ollama at $(OLLAMA_URL)" \
		|| { echo -e "$(RED)Error: container cannot reach $(OLLAMA_URL). See 'Troubleshooting' in README.md.$(RESET)"; exit 1; }
	@$(ENGINE) run --rm -e SKIP_OLLAMA_CHECK=1 -e MODEL="$(MODEL)" -e OLLAMA_URL="$(OLLAMA_URL)" $(IMAGE) \
		bash -c 'curl -fsS "$$OLLAMA_URL/api/tags" | jq -e --arg m "$$MODEL" "any(.models[]?; .name == \$$m or .model == \$$m)" >/dev/null' \
		&& echo -e "$(GREEN)✓$(RESET) Model '$(MODEL)' is available" \
		|| { echo -e "$(YELLOW)Warning: model '$(MODEL)' not found on host Ollama. Run 'make pull MODEL=$(MODEL)' or see 'make models'.$(RESET)"; exit 1; }

## version: Show pi, Node.js, Go, Lean, optional Rust/LaTeX, and tool versions inside the image
version: image
	@$(ENGINE) run --rm -e SKIP_OLLAMA_CHECK=1 -v "$(LEAN_VOLUME):$(LEAN_PATH):U" $(IMAGE) \
		bash -c 'echo "pi:            $$(pi --version)"; \
			echo "node:          $$(node -v)"; \
			echo "python:        $$(python3 --version)"; \
			echo "git:           $$(git --version)"; \
			echo "go:            $$(go version)"; \
			echo "gopls:         $$(gopls version 2>/dev/null | head -1)"; \
			echo "golangci-lint: $$(golangci-lint --version 2>/dev/null | head -1)"; \
			echo "dlv:           $$(dlv version 2>/dev/null | sed -n "s/^Version: //p")"; \
			echo "go tools:      $$(ls /opt/go-tools/bin | tr "\n" " ")"; \
			if command -v rustc >/dev/null 2>&1; then \
				echo "rustc:         $$(rustc --version)"; \
				echo "cargo:         $$(cargo --version)"; \
				echo "clippy:        $$(cargo clippy --version 2>/dev/null)"; \
				echo "rustfmt:       $$(rustfmt --version 2>/dev/null)"; \
				echo "rust-analyzer: $$(rust-analyzer --version 2>/dev/null)"; \
				echo "rust tools:    $$(ls /opt/rust-tools/bin 2>/dev/null | tr "\n" " ")"; \
			else \
				echo "rust:          not installed (rebuild with: make build WITH_RUST=1)"; \
			fi; \
			if command -v pdflatex >/dev/null 2>&1; then \
				echo "pdflatex:      $$(pdflatex --version 2>/dev/null | head -1)"; \
				echo "latexmk:       $$(latexmk -v 2>/dev/null | grep -m1 -E "Version|Latexmk")"; \
			else \
				echo "latex:         not installed (rebuild with: make build WITH_LATEX=1)"; \
			fi; \
			echo "lean:          $$(cd "$$LEAN_ENV_DIR" 2>/dev/null && lean --version 2>/dev/null || echo "not set up (run: make lean-setup)")"'

## clean: Remove the container image
clean: check-engine
	@$(ENGINE) rmi -f $(IMAGE) || true

## clean-state: Delete the saved pi session history volume
clean-state: check-engine
	@$(ENGINE) volume rm -f $(STATE_VOLUME) || true

## clean-go-cache: Delete the saved Go module/build cache volume
clean-go-cache: check-engine
	@$(ENGINE) volume rm -f $(GO_CACHE_VOLUME) || true

## clean-cargo-cache: Delete the saved Cargo registry/git and sccache volume
clean-cargo-cache: check-engine
	@$(ENGINE) volume rm -f $(CARGO_CACHE_VOLUME) || true

## lean-setup: Install Lean + prebuilt Mathlib into the pi-dev-lean volume (one time, ~7 GB)
lean-setup: image check-dir check-lean-mem
	@$(ENGINE) run $(BATCH_RUN_FLAGS) -e SKIP_OLLAMA_CHECK=1 $(IMAGE) lean-setup

## lean-update: Update the shared Lean project to the latest Mathlib
lean-update: image check-dir check-lean-mem
	@$(ENGINE) run $(BATCH_RUN_FLAGS) -e SKIP_OLLAMA_CHECK=1 $(IMAGE) lean-setup --update

## lean-check: Check a proof in HOST_DIR against Mathlib (make lean-check FILE=proof.lean)
lean-check: image check-dir
	@[ -n "$(FILE)" ] || { echo -e "$(RED)Usage: make lean-check FILE=<path relative to $(HOST_DIR_ABS)>$(RESET)"; exit 2; }
	@$(ENGINE) run $(BATCH_RUN_FLAGS) -e SKIP_OLLAMA_CHECK=1 $(IMAGE) lean-check "$(FILE)"

## clean-lean: Delete the Lean/Mathlib volume (re-create with make lean-setup)
clean-lean: check-engine
	@$(ENGINE) volume rm -f $(LEAN_VOLUME) || true

# Loading all of Mathlib needs several GB of RAM inside the Podman machine (warning only)
check-lean-mem:
	@mem="$$($(ENGINE) machine inspect --format '{{.Resources.Memory}}' 2>/dev/null | head -1)"; \
	if [ -n "$$mem" ] && [ "$$mem" -lt $(LEAN_MIN_MEM_MB) ] 2>/dev/null; then \
		echo -e "$(YELLOW)Warning: the Podman machine has $$mem MB of memory; Mathlib needs about $(LEAN_MIN_MEM_MB) MB.$(RESET)"; \
		echo "  Increase it with: podman machine stop && podman machine set --memory $(LEAN_MIN_MEM_MB) && podman machine start"; \
	fi

## ollama-config: Set host Ollama flash attention / KV cache / keep-alive (and optional CONTEXT_LENGTH), restart Ollama
ollama-config:
	@$(OLLAMA_HELPER) config
	@$(OLLAMA_HELPER) restart

## restart-ollama: Cleanly quit and relaunch the host Ollama app
restart-ollama:
	@$(OLLAMA_HELPER) restart

## ollama-persist: Keep host Ollama settings across reboots (LaunchAgent)
ollama-persist:
	@$(OLLAMA_HELPER) persist

## ollama-unpersist: Remove the LaunchAgent created by ollama-persist
ollama-unpersist:
	@$(OLLAMA_HELPER) unpersist

## ollama-status: Show host Ollama settings and the active context window
ollama-status:
	@$(OLLAMA_HELPER) status
