#!/usr/bin/env bash
set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true

SERVER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_PATH="${SERVER_DIR}/systemd/myou-proxy.service.template"
UPDATE_SERVICE_TEMPLATE="${SERVER_DIR}/systemd/myou-ytdlp-update.service.template"
UPDATE_TIMER_TEMPLATE="${SERVER_DIR}/systemd/myou-ytdlp-update.timer.template"

PORT="8090"
UDP_PORT="8091"
BROWSER="chrome"
SERVICE_NAME="myou-proxy"
TARGET_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
NO_START=0
SKIP_YTDLP_DOWNLOAD=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Renders and installs the Myou proxy systemd user service.

Options:
  --port <port>            HTTP proxy port (default: 8090)
  --udp-port <port>        UDP discovery port (default: 8091)
  --browser <name>         Browser for YouTube cookies (default: chrome)
  --service-name <name>    systemd unit name without .service (default: myou-proxy)
  --target-dir <dir>       Destination directory (default: ~/.config/systemd/user)
  --no-start               Only render and write unit files; skip systemctl calls
  --skip-ytdlp-download    Skip bootstrapping server/bin/yt-dlp if missing
  -h, --help               Show this help message
EOF
}

validate_port() {
  local label="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[1-9][0-9]{0,4}$ ]] || (( value > 65535 )); then
    echo "Error: invalid ${label} '${value}' (expected integer 1..65535)" >&2
    exit 1
  fi
}

validate_token() {
  local label="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "Error: invalid ${label} '${value}' (must start with alphanumeric; allowed: A-Z, a-z, 0-9, ., _, -)" >&2
    exit 1
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port)
      [[ $# -ge 2 ]] || { echo "Error: --port requires a value" >&2; exit 1; }
      PORT="$2"
      shift 2
      ;;
    --udp-port)
      [[ $# -ge 2 ]] || { echo "Error: --udp-port requires a value" >&2; exit 1; }
      UDP_PORT="$2"
      shift 2
      ;;
    --browser)
      [[ $# -ge 2 ]] || { echo "Error: --browser requires a value" >&2; exit 1; }
      BROWSER="$2"
      shift 2
      ;;
    --service-name)
      [[ $# -ge 2 ]] || { echo "Error: --service-name requires a value" >&2; exit 1; }
      SERVICE_NAME="$2"
      shift 2
      ;;
    --target-dir)
      [[ $# -ge 2 ]] || { echo "Error: --target-dir requires a value" >&2; exit 1; }
      TARGET_DIR="$2"
      shift 2
      ;;
    --no-start)
      NO_START=1
      shift
      ;;
    --skip-ytdlp-download)
      SKIP_YTDLP_DOWNLOAD=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

SERVICE_NAME="${SERVICE_NAME%.service}"
validate_port "port" "$PORT"
validate_port "udp-port" "$UDP_PORT"
validate_token "browser" "$BROWSER"
validate_token "service-name" "$SERVICE_NAME"

if [[ -z "$TARGET_DIR" ]]; then
  echo "Error: --target-dir must not be empty" >&2
  exit 1
fi

for tpl in "$TEMPLATE_PATH" "$UPDATE_SERVICE_TEMPLATE" "$UPDATE_TIMER_TEMPLATE"; do
  if [[ ! -f "$tpl" ]]; then
    echo "Error: template not found at ${tpl}" >&2
    exit 1
  fi
done

UPDATE_SERVICE_NAME="${SERVICE_NAME}-ytdlp-update"
escaped_server_dir="${SERVER_DIR//%/%%}"
mkdir -p "$TARGET_DIR"

ACTIVE_TMP_FILE=""
cleanup_tmp() {
  if [[ -n "$ACTIVE_TMP_FILE" ]]; then
    rm -f "$ACTIVE_TMP_FILE"
  fi
}
trap cleanup_tmp EXIT

render_and_install_unit() {
  local template_file="$1"
  local dest_name="$2"
  local content
  content="$(<"$template_file")"
  content="${content//__PORT__/$PORT}"
  content="${content//__UDP_PORT__/$UDP_PORT}"
  content="${content//__BROWSER__/$BROWSER}"
  content="${content//__UPDATE_SERVICE_NAME__/$UPDATE_SERVICE_NAME}"
  content="${content//__SERVER_DIR__/$escaped_server_dir}"

  local dest_path="${TARGET_DIR}/${dest_name}"
  ACTIVE_TMP_FILE="$(mktemp "${TARGET_DIR}/.${dest_name}.XXXXXX")"
  printf '%s\n' "$content" > "$ACTIVE_TMP_FILE"
  chmod 0644 "$ACTIVE_TMP_FILE"
  mv "$ACTIVE_TMP_FILE" "$dest_path"
  ACTIVE_TMP_FILE=""
  echo "Installed systemd unit: ${dest_path}"
}

render_and_install_unit "$TEMPLATE_PATH" "${SERVICE_NAME}.service"
render_and_install_unit "$UPDATE_SERVICE_TEMPLATE" "${UPDATE_SERVICE_NAME}.service"
render_and_install_unit "$UPDATE_TIMER_TEMPLATE" "${UPDATE_SERVICE_NAME}.timer"

if [[ "$NO_START" -eq 0 ]]; then
  if [[ "$SKIP_YTDLP_DOWNLOAD" -eq 0 && ! -x "${SERVER_DIR}/bin/yt-dlp" && -x "${SERVER_DIR}/update_ytdlp.sh" ]]; then
    "${SERVER_DIR}/update_ytdlp.sh"
  fi
  if [[ -z "${XDG_RUNTIME_DIR:-}" && -S "/run/user/$(id -u)/bus" ]]; then
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
    export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"
  fi
  systemctl --user daemon-reload
  systemctl --user enable -- "${SERVICE_NAME}.service"
  systemctl --user restart -- "${SERVICE_NAME}.service"
  systemctl --user enable --now -- "${UPDATE_SERVICE_NAME}.timer"

  echo ""
  echo "Service and nightly yt-dlp update timer enabled. Useful commands:"
  echo "  systemctl --user status ${SERVICE_NAME}"
  echo "  systemctl --user restart ${SERVICE_NAME}"
  echo "  systemctl --user list-timers ${UPDATE_SERVICE_NAME}.timer"
  echo "  journalctl --user -u ${SERVICE_NAME} -f"
  echo "  journalctl --user -u ${UPDATE_SERVICE_NAME} -n 50"
fi
