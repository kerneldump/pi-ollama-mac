#!/usr/bin/env bash
# ==============================================================================
# Container entrypoint: point pi at host Ollama and the selected model, then exec.
# ==============================================================================

set -euo pipefail

MODEL="${MODEL:-qwen3.8:27b}"
OLLAMA_URL="${OLLAMA_URL:-http://host.containers.internal:11434}"
OLLAMA_URL="${OLLAMA_URL%/}"

AGENT_DIR="${HOME}/.pi/agent"
SETTINGS_FILE="${AGENT_DIR}/settings.json"
MODELS_FILE="${AGENT_DIR}/models.json"

YELLOW="\033[1;33m"
BLUE="\033[0;34m"
NC="\033[0m"

warn() { echo -e "${YELLOW}[pi-container WARN]${NC} $*" >&2; }
info() { echo -e "${BLUE}[pi-container]${NC} $*" >&2; }

# Rewrite settings.json / models.json in place for this run.
tmp="$(mktemp)"
jq --arg m "${MODEL}" '.defaultProvider = "ollama" | .defaultModel = $m' \
    "${SETTINGS_FILE}" > "${tmp}" && cat "${tmp}" > "${SETTINGS_FILE}"

jq --arg m "${MODEL}" --arg u "${OLLAMA_URL}/v1" \
    '.providers.ollama.baseUrl = $u | .providers.ollama.models = [{ "id": $m }]' \
    "${MODELS_FILE}" > "${tmp}" && cat "${tmp}" > "${MODELS_FILE}"
rm -f "${tmp}"

# Connectivity + model sanity checks (warnings only; never block startup).
if [[ "${SKIP_OLLAMA_CHECK:-0}" != "1" ]]; then
    if tags="$(curl -fsS --max-time 5 "${OLLAMA_URL}/api/tags" 2>/dev/null)"; then
        if ! jq -e --arg m "${MODEL}" 'any(.models[]?; .name == $m or .model == $m)' >/dev/null <<<"${tags}"; then
            warn "Model '${MODEL}' was not found on host Ollama. Available models:"
            jq -r '.models[]?.name' <<<"${tags}" | sed 's/^/    /' >&2
            warn "Download it on the Mac with 'make pull MODEL=${MODEL}', or select another: make run MODEL=<name>"
        else
            info "Using model '${MODEL}' via ${OLLAMA_URL}"
        fi
    else
        warn "Cannot reach Ollama at ${OLLAMA_URL}."
        warn "Make sure Ollama.app is running on the Mac, then run 'make check' for diagnostics."
    fi

    if [[ -n "${LEAN_ENV_DIR:-}" && ! -d "${LEAN_ENV_DIR}/.lake/packages/mathlib" ]]; then
        info "Lean/Mathlib is not set up yet. Run 'make lean-setup' on the Mac to enable lean-check."
    fi
fi

# Enable sccache for Rust builds when the optional Rust toolchain is installed
# (respects any explicit RUSTC_WRAPPER value passed into the container).
if [[ -z "${RUSTC_WRAPPER+x}" ]] && command -v sccache >/dev/null 2>&1; then
    export RUSTC_WRAPPER="sccache"
fi

exec "$@"
