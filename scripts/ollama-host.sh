#!/usr/bin/env bash
# ==============================================================================
# Host-side helper for the native macOS Ollama app (runs on the Mac, not in the
# container). Configures context window / memory settings, restarts Ollama.app,
# checks installation variants (Ollama.app vs Homebrew CLI formula), and pulls
# models.
#
# Usage: ollama-host.sh {config|restart|persist|unpersist|status|check-install|pull <model>}
#
# CONTEXT_LENGTH is empty by default: the context window is then taken from the
# Ollama app's Settings slider, and any OLLAMA_CONTEXT_LENGTH launchctl override
# is removed so the two settings can't conflict. Set CONTEXT_LENGTH=<tokens> to
# use a launchctl override instead (e.g. for Ollama versions without the slider).
# ==============================================================================

set -euo pipefail

CONTEXT_LENGTH="${CONTEXT_LENGTH:-}"
FLASH_ATTENTION="${FLASH_ATTENTION-1}"
KV_CACHE_TYPE="${KV_CACHE_TYPE-f16}"
KEEP_ALIVE="${KEEP_ALIVE-30m}"
OLLAMA_PORT="${OLLAMA_PORT:-11434}"

PLIST_LABEL="dev.pi.ollama-env"
PLIST_FILE="${HOME}/Library/LaunchAgents/${PLIST_LABEL}.plist"
VARS=(OLLAMA_CONTEXT_LENGTH OLLAMA_FLASH_ATTENTION OLLAMA_KV_CACHE_TYPE OLLAMA_KEEP_ALIVE)

GREEN="\033[0;32m"
YELLOW="\033[1;33m"
RED="\033[0;31m"
CYAN="\033[0;36m"
NC="\033[0m"

ok()   { echo -e "${GREEN}✓${NC} $*"; }
info() { echo -e "${CYAN}$*${NC}"; }
warn() { echo -e "${YELLOW}Warning:${NC} $*" >&2; }
die()  { echo -e "${RED}Error:${NC} $*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "This helper only runs on macOS."

value_for() {
    case "$1" in
        OLLAMA_CONTEXT_LENGTH)  echo "${CONTEXT_LENGTH}" ;;
        OLLAMA_FLASH_ATTENTION) echo "${FLASH_ATTENTION}" ;;
        OLLAMA_KV_CACHE_TYPE)   echo "${KV_CACHE_TYPE}" ;;
        OLLAMA_KEEP_ALIVE)      echo "${KEEP_ALIVE}" ;;
    esac
}

find_ollama_app() {
    if [[ -d "/Applications/Ollama.app" ]]; then
        echo "/Applications/Ollama.app"
    elif [[ -d "${HOME}/Applications/Ollama.app" ]]; then
        echo "${HOME}/Applications/Ollama.app"
    fi
}

find_ollama_bin() {
    if command -v ollama >/dev/null 2>&1; then
        command -v ollama
        return 0
    fi
    local app
    app="$(find_ollama_app)"
    if [[ -n "${app}" && -x "${app}/Contents/Resources/ollama" ]]; then
        echo "${app}/Contents/Resources/ollama"
        return 0
    fi
    return 1
}

is_brew_cli_ollama() {
    local bin resolved=""
    bin="$(command -v ollama 2>/dev/null || true)"
    if [[ -n "${bin}" ]]; then
        if command -v realpath >/dev/null 2>&1; then
            resolved="$(realpath "${bin}" 2>/dev/null || true)"
        elif [[ -L "${bin}" ]]; then
            resolved="$(readlink "${bin}" 2>/dev/null || true)"
        fi
        if [[ "${bin}" == *"/Cellar/ollama/"* || "${resolved}" == *"/Cellar/ollama/"* ]]; then
            return 0
        fi
    fi
    pgrep -f "/Cellar/ollama/" >/dev/null 2>&1
}

check_ollama_install() {
    local quiet_ok="${1:-0}"
    local app
    app="$(find_ollama_app)"
    if [[ -z "${app}" ]]; then
        if is_brew_cli_ollama; then
            warn "Detected the Homebrew CLI-only 'ollama' formula without Ollama.app."
            warn "This setup targets Ollama.app (for GUI context settings and launchctl management)."
            echo "  To switch to Ollama.app:" >&2
            echo "    brew services stop ollama 2>/dev/null || true" >&2
            echo "    brew uninstall ollama && brew install --cask ollama-app" >&2
            echo "  (Or download Ollama.app directly from https://ollama.com/download)" >&2
        else
            warn "Ollama.app was not found in /Applications or ~/Applications."
            echo "  Install via Homebrew: brew install --cask ollama-app" >&2
            echo "  Or download from:     https://ollama.com/download" >&2
        fi
    elif is_brew_cli_ollama; then
        warn "Both Ollama.app (${app}) and the Homebrew CLI 'ollama' formula are installed."
        warn "To avoid port ${OLLAMA_PORT} conflicts with brew services, remove the CLI formula:"
        echo "    brew services stop ollama 2>/dev/null || true && brew uninstall ollama" >&2
    elif [[ "${quiet_ok}" != "1" ]]; then
        ok "Ollama.app is installed (${app})"
    fi
}

ollama_running() {
    pgrep -xq Ollama || pgrep -xq ollama
}

api_up() {
    curl -fsS --max-time 2 "http://localhost:${OLLAMA_PORT}/api/version" >/dev/null 2>&1
}

cmd_config() {
    check_ollama_install 1
    if [[ "${KV_CACHE_TYPE}" != "f16" && "${FLASH_ATTENTION}" != "1" ]]; then
        warn "KV_CACHE_TYPE=${KV_CACHE_TYPE} requires FLASH_ATTENTION=1; Ollama will ignore it otherwise."
    fi
    info "Setting Ollama environment for the current login session (launchctl setenv)..."
    for var in "${VARS[@]}"; do
        local value
        value="$(value_for "${var}")"
        if [[ -z "${value}" ]]; then
            launchctl unsetenv "${var}"
            if [[ "${var}" == "OLLAMA_CONTEXT_LENGTH" ]]; then
                ok "${var} cleared (context length comes from the Ollama app's Settings slider)"
            else
                ok "${var} cleared (Ollama default applies)"
            fi
        else
            launchctl setenv "${var}" "${value}"
            ok "${var}=${value}"
        fi
    done
    if [[ -n "${CONTEXT_LENGTH}" ]]; then
        warn "OLLAMA_CONTEXT_LENGTH is set via launchctl. Avoid also changing the Ollama app's context slider; use one or the other."
    fi
}

cmd_restart() {
    local app
    app="$(find_ollama_app)"
    if [[ -z "${app}" ]]; then
        check_ollama_install 1
        die "Cannot launch Ollama.app because it is not installed in /Applications or ~/Applications."
    fi
    check_ollama_install 1

    if ollama_running; then
        info "Quitting Ollama..."
        osascript -e 'quit app "Ollama"' >/dev/null 2>&1 || killall Ollama 2>/dev/null || true

        # Wait for the app and its server process to fully exit (avoids LaunchServices error -600)
        for _ in $(seq 1 20); do
            ollama_running || break
            sleep 1
        done
        if ollama_running; then
            warn "Ollama did not quit after 20s; terminating remaining processes."
            killall Ollama ollama 2>/dev/null || true
            sleep 2
        fi
        ok "Ollama stopped."
    fi

    info "Starting ${app}..."
    local started=0
    for _ in 1 2 3; do
        if open -a "${app}" 2>/dev/null; then
            started=1
            break
        fi
        sleep 2
    done
    [[ "${started}" -eq 1 ]] || die "Could not launch ${app}. Try opening it manually from Finder."

    for _ in $(seq 1 30); do
        if api_up; then
            ok "Ollama is serving on localhost:${OLLAMA_PORT}."
            return 0
        fi
        sleep 1
    done
    die "Ollama launched but the API did not respond on localhost:${OLLAMA_PORT} within 30s."
}

cmd_persist() {
    check_ollama_install 1
    info "Writing ${PLIST_FILE} so these settings survive reboots..."
    mkdir -p "$(dirname "${PLIST_FILE}")"

    local script=""
    for var in "${VARS[@]}"; do
        local value
        value="$(value_for "${var}")"
        # Empty values are left out, so the Ollama app's own setting applies.
        [[ -n "${value}" ]] || continue
        script+="/bin/launchctl setenv ${var} '${value}'; "
    done
    [[ -n "${script}" ]] || die "Nothing to persist: all settings are empty."

    cat > "${PLIST_FILE}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${PLIST_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/sh</string>
        <string>-c</string>
        <string>${script}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF

    launchctl unload "${PLIST_FILE}" 2>/dev/null || true
    launchctl load "${PLIST_FILE}"
    ok "LaunchAgent ${PLIST_LABEL} installed and loaded."

    local legacy="${HOME}/Library/LaunchAgents/setenv.OLLAMA_CONTEXT_LENGTH.plist"
    if [[ -f "${legacy}" ]]; then
        warn "Found older ${legacy}; it may override OLLAMA_CONTEXT_LENGTH at login. Remove it with:"
        echo "    launchctl unload \"${legacy}\" && rm \"${legacy}\""
    fi
}

cmd_unpersist() {
    if [[ -f "${PLIST_FILE}" ]]; then
        launchctl unload "${PLIST_FILE}" 2>/dev/null || true
        rm -f "${PLIST_FILE}"
        ok "Removed ${PLIST_FILE}."
    else
        ok "No LaunchAgent installed."
    fi
}

cmd_status() {
    check_ollama_install 0
    echo ""
    info "launchctl environment (what Ollama.app sees on launch):"
    for var in "${VARS[@]}"; do
        local current
        current="$(launchctl getenv "${var}" 2>/dev/null || true)"
        if [[ -z "${current}" && "${var}" == "OLLAMA_CONTEXT_LENGTH" ]]; then
            current="(not set: Ollama app Settings slider applies)"
        elif [[ -z "${current}" ]]; then
            current="(not set: Ollama default)"
        fi
        printf "  %-24s %s\n" "${var}" "${current}"
    done
    local wired_mb
    if wired_mb="$(/usr/sbin/sysctl -n iogpu.wired_limit_mb 2>/dev/null)"; then
        if [[ "${wired_mb}" == "0" ]]; then
            printf "  %-24s %s\n" "iogpu.wired_limit_mb" "0 (macOS default ~75% of RAM)"
        else
            printf "  %-24s %s\n" "iogpu.wired_limit_mb" "${wired_mb} MB (~$((wired_mb / 1024)) GB custom Metal limit)"
        fi
    fi
    echo ""
    if [[ -f "${PLIST_FILE}" ]]; then
        ok "Persisted via ${PLIST_FILE}"
    else
        warn "Not persisted across reboots (run: make ollama-persist)"
    fi
    echo ""
    if api_up; then
        ok "Ollama API is up on localhost:${OLLAMA_PORT}"
        local ollama_bin
        if ollama_bin="$(find_ollama_bin)"; then
            echo ""
            info "Loaded models (CONTEXT column shows the active context window):"
            "${ollama_bin}" ps || true
        fi
    else
        warn "Ollama API is not responding on localhost:${OLLAMA_PORT}"
    fi
}

cmd_pull() {
    local model="${1:-}"
    [[ -n "${model}" ]] || die "Usage: $0 pull <model>"
    check_ollama_install 1

    local ollama_bin
    ollama_bin="$(find_ollama_bin)" || die "Could not find the 'ollama' CLI. Install Ollama.app ('brew install --cask ollama-app' or https://ollama.com/download)."

    if ! api_up; then
        die "Ollama is not responding on localhost:${OLLAMA_PORT}. Start Ollama.app (or run 'make restart-ollama') first."
    fi

    info "Pulling model '${model}' on host Ollama..."
    OLLAMA_HOST="127.0.0.1:${OLLAMA_PORT}" "${ollama_bin}" pull "${model}"
    ok "Model '${model}' is ready."
}

case "${1:-}" in
    config)        cmd_config ;;
    restart)       cmd_restart ;;
    persist)       cmd_persist ;;
    unpersist)     cmd_unpersist ;;
    status)        cmd_status ;;
    check-install) check_ollama_install 0 ;;
    pull)          shift; cmd_pull "${1:-}" ;;
    *)             die "Usage: $0 {config|restart|persist|unpersist|status|check-install|pull <model>}" ;;
esac
