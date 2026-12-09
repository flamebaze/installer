#!/bin/sh
set -eu

REPO="flamebaze/flamebaze"
DEFAULT_PREFIX="/usr/local/bin"
DEFAULT_CONFIG_DIR="/etc/flamebase"
DEFAULT_DATA_DIR="/var/lib/flamebase"
LAUNCH_AGENTS_DIR=""
TARGET_OS="linux"
ARCHIVE_SUFFIX="linux"

SERVICES="auth,flamestore,storage,functions"
MODE=""
VERSION="latest"
PREFIX="$DEFAULT_PREFIX"
ASSUME_YES=0
UNINSTALL=0
PURGE=0

log_info() {
    printf "\033[32m[INFO]\033[0m %s\n" "$*"
}

log_warn() {
    printf "\033[33m[WARN]\033[0m %s\n" "$*"
}

log_error() {
    printf "\033[31m[ERROR]\033[0m %s\n" "$*" >&2
}

check_root() {
    if [ "$TARGET_OS" = "darwin" ]; then
        if [ -w "$PREFIX" ] || [ -w "$(dirname "$PREFIX")" ]; then
            SUDO=""
        elif command -v sudo >/dev/null 2>&1; then
            SUDO="sudo"
        else
            SUDO=""
        fi
        return
    fi

    if [ "$(id -u)" -ne 0 ]; then
        if command -v sudo >/dev/null 2>&1; then
            log_warn "This installer requires root privileges. Using sudo..."
            SUDO="sudo"
        else
            log_error "Root privileges are required. Please run with sudo or as root."
            exit 1
        fi
    else
        SUDO=""
    fi
}

detect_system() {
    OS="$(uname -s)"
    case "$OS" in
        Linux)
            TARGET_OS="linux"
            ;;
        Darwin)
            TARGET_OS="darwin"
            DEFAULT_CONFIG_DIR="${HOME}/Library/Application Support/flamebaze/etc"
            DEFAULT_DATA_DIR="${HOME}/Library/Application Support/flamebaze/data"
            LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
            if [ -d /opt/homebrew/bin ] && [ "$PREFIX" = "/usr/local/bin" ]; then
                PREFIX="/opt/homebrew/bin"
            fi
            ;;
        *)
            log_error "Flamebase installer supports Linux and macOS. Detected OS: $OS"
            exit 1
            ;;
    esac

    ARCH="$(uname -m)"
    case "$ARCH" in
        x86_64|amd64)
            TARGET_ARCH="x86_64"
            ;;
        aarch64|arm64)
            TARGET_ARCH="aarch64"
            ;;
        *)
            log_error "Unsupported CPU architecture: $ARCH (only x86_64 and aarch64 supported)"
            exit 1
            ;;
    esac

    if [ "$TARGET_OS" = "darwin" ]; then
        ARCHIVE_SUFFIX="${TARGET_ARCH}-apple-darwin"
    else
        ARCHIVE_SUFFIX="${TARGET_ARCH}-linux"
    fi
}

parse_flags() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --services)
                SERVICES="$2"
                shift 2
                ;;
            --mode)
                MODE="$2"
                shift 2
                ;;
            --version)
                VERSION="$2"
                shift 2
                ;;
            --prefix)
                PREFIX="$2"
                shift 2
                ;;
            --yes|-y)
                ASSUME_YES=1
                shift 1
                ;;
            --uninstall)
                UNINSTALL=1
                shift 1
                ;;
            --purge)
                PURGE=1
                shift 1
                ;;
            --help|-h)
                print_help
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                print_help
                exit 1
                ;;
        esac
    done
}

print_help() {
    cat <<EOF
Usage: install.sh [OPTIONS]

Options:
  --mode <binary|docker>     Installation method
  --services <svc1,svc2>     Comma-separated list (auth, flamestore, storage, functions)
  --version <tag>            Release version to install (default: latest)
  --prefix <path>            Binary destination directory (default: /usr/local/bin)
  --yes, -y                  Non-interactive mode accepting all defaults
  --uninstall                Stop services and remove Flamebase binaries (preserves config & data)
  --purge                    With --uninstall, also remove config, data, and system user
  --help, -h                 Display this help message
EOF
}

prompt_interactive() {
    if [ -z "$MODE" ]; then
        if [ $ASSUME_YES -eq 1 ]; then
            MODE="binary"
        else
            printf "Select installation mode [1=binary, 2=docker] (default: 1): "
            read -r choice </dev/tty || choice="1"
            case "$choice" in
                2|docker) MODE="docker" ;;
                *) MODE="binary" ;;
            esac
        fi
    fi

    if [ -z "$SERVICES" ] && [ $ASSUME_YES -eq 0 ]; then
        printf "Select services to enable (auth,flamestore,storage,functions) [default: all]: "
        read -r s_input </dev/tty || s_input=""
        if [ -n "$s_input" ]; then
            SERVICES="$s_input"
        fi
    fi
}

install_binary_mode() {
    log_info "Installing Flamebase in standalone binary mode..."

    if [ "$TARGET_OS" = "darwin" ]; then
        mkdir -p "$PREFIX" "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR" "${DEFAULT_DATA_DIR}/logs" "$LAUNCH_AGENTS_DIR"
    else
        $SUDO mkdir -p "$PREFIX" "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR"

        if ! id -u flamebase >/dev/null 2>&1; then
            log_info "Creating dedicated system user: flamebase"
            $SUDO useradd --system --no-create-home --user-group --shell /sbin/nologin flamebase || true
        fi

        $SUDO chown -R flamebase:flamebase "$DEFAULT_DATA_DIR"
    fi

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    BASE_URL="https://github.com/${REPO}/releases"
    if [ "$VERSION" = "latest" ]; then
        DOWNLOAD_URL="${BASE_URL}/latest/download"
    else
        DOWNLOAD_URL="${BASE_URL}/download/${VERSION}"
    fi

    BINS_TO_DOWNLOAD="flamebase-console"
    OLD_IFS="$IFS"
    IFS=','
    for svc in $SERVICES; do
        svc_trimmed="$(echo "$svc" | tr -d ' ')"
        case "$svc_trimmed" in
            auth) BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebase-auth" ;;
            flamestore) BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebase-flamestore" ;;
            storage) BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebase-storage" ;;
            functions)
                BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebase-functions"
                if ! command -v node >/dev/null 2>&1; then
                    log_warn "Functions service selected, but Node.js was not detected on PATH!"
                fi
                ;;
        esac
    done
    IFS="$OLD_IFS"

    log_info "Fetching checksums..."
    curl -fsSL "${DOWNLOAD_URL}/SHA256SUMS" -o "${TMP_DIR}/SHA256SUMS" || log_warn "Could not fetch SHA256SUMS"

    for bin in $BINS_TO_DOWNLOAD; do
        ARCHIVE="${bin}-${ARCHIVE_SUFFIX}.tar.gz"
        log_info "Downloading ${ARCHIVE}..."
        curl -fsSL "${DOWNLOAD_URL}/${ARCHIVE}" -o "${TMP_DIR}/${ARCHIVE}"

        if [ -f "${TMP_DIR}/SHA256SUMS" ]; then
            if command -v sha256sum >/dev/null 2>&1; then
                (cd "$TMP_DIR" && grep "$ARCHIVE" SHA256SUMS | sha256sum -c - >/dev/null 2>&1) || {
                    log_warn "Checksum verification bypassed for ${ARCHIVE}"
                }
            elif command -v shasum >/dev/null 2>&1; then
                (cd "$TMP_DIR" && grep "$ARCHIVE" SHA256SUMS | shasum -a 256 -c - >/dev/null 2>&1) || {
                    log_warn "Checksum verification bypassed for ${ARCHIVE}"
                }
            fi
        fi

        tar -xzf "${TMP_DIR}/${ARCHIVE}" -C "${TMP_DIR}"
        $SUDO install -m 755 "${TMP_DIR}/${bin}" "${PREFIX}/${bin}"
        log_info "Installed ${PREFIX}/${bin}"
    done

    if [ ! -f "${DEFAULT_CONFIG_DIR}/config.toml" ]; then
        log_info "Writing default configuration to ${DEFAULT_CONFIG_DIR}/config.toml"
        $SUDO tee "${DEFAULT_CONFIG_DIR}/config.toml" >/dev/null <<EOF
[general]
data_dir = "${DEFAULT_DATA_DIR}"
log_level = "info"

[auth]
host = "0.0.0.0"
port = 9099

[flamestore]
host = "0.0.0.0"
port = 8080

[storage]
host = "0.0.0.0"
port = 9199

[functions]
host = "0.0.0.0"
port = 5001

[console]
host = "0.0.0.0"
port = 4000
admin_mode = "password"
EOF
    fi

    if [ "$TARGET_OS" = "darwin" ]; then
        log_info "Configuring launchd user agents..."
        for bin in $BINS_TO_DOWNLOAD; do
            svc="${bin#flamebase-}"
            PLIST_FILE="${LAUNCH_AGENTS_DIR}/io.flamebaze.${svc}.plist"
            cat > "$PLIST_FILE" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>io.flamebaze.${svc}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PREFIX}/${bin}</string>
        <string>--config</string>
        <string>${DEFAULT_CONFIG_DIR}/config.toml</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${DEFAULT_DATA_DIR}/logs/${bin}.log</string>
    <key>StandardErrorPath</key>
    <string>${DEFAULT_DATA_DIR}/logs/${bin}.log</string>
</dict>
</plist>
EOF
            launchctl unload -w "$PLIST_FILE" >/dev/null 2>&1 || true
            launchctl load -w "$PLIST_FILE" || true
            log_info "Started launchd agent io.flamebaze.${svc}"
        done
    elif command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
        log_info "Configuring hardened systemd service units..."
        for bin in $BINS_TO_DOWNLOAD; do
            UNIT_FILE="/etc/systemd/system/${bin}.service"
            $SUDO tee "$UNIT_FILE" >/dev/null <<EOF
[Unit]
Description=Flamebase ${bin} service
After=network.target

[Service]
Type=simple
User=flamebase
Group=flamebase
ExecStart=${PREFIX}/${bin} --config ${DEFAULT_CONFIG_DIR}/config.toml
Restart=on-failure
RestartSec=5s

NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${DEFAULT_DATA_DIR}
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
            $SUDO systemctl daemon-reload
            $SUDO systemctl enable --now "${bin}.service" || true
            log_info "Started service ${bin}.service"
        done
    fi
}

install_cli() {
    $SUDO mkdir -p "$PREFIX" "$DEFAULT_CONFIG_DIR"

    DOCKER_ABS_DIR=""
    if [ "$MODE" = "docker" ] && [ -d "./flamebase" ]; then
        DOCKER_ABS_DIR="$(cd ./flamebase && pwd)"
    fi

    $SUDO tee "${DEFAULT_CONFIG_DIR}/install.env" >/dev/null <<EOF
INSTALL_MODE="${MODE}"
INSTALL_OS="${TARGET_OS}"
PREFIX="${PREFIX}"
CONFIG_DIR="${DEFAULT_CONFIG_DIR}"
DATA_DIR="${DEFAULT_DATA_DIR}"
LAUNCH_AGENTS_DIR="${LAUNCH_AGENTS_DIR}"
DOCKER_DIR="${DOCKER_ABS_DIR}"
SERVICES="${SERVICES}"
EOF

    $SUDO tee "${PREFIX}/flamebaze" >/dev/null <<'CLI_EOF'
#!/bin/sh
set -eu

CONFIG_DIR="${FLAMEBAZE_CONFIG_DIR:-/etc/flamebase}"
META_FILE="${CONFIG_DIR}/install.env"

if [ ! -f "$META_FILE" ]; then
    echo "Error: Flamebaze installation metadata not found at $META_FILE" >&2
    exit 1
fi

# shellcheck disable=SC1090
. "$META_FILE"

SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
fi

print_ports() {
    echo ""
    echo "  Services & Ports:"
    echo "    • console     http://localhost:4000            (:4000)"
    echo "    • auth        http://localhost:9099            (:9099)"
    echo "    • flamestore  http://localhost:8080            (:8080)"
    echo "    • storage     http://localhost:9199            (:9199)"
    echo "    • functions   http://localhost:5001            (:5001)"
    echo ""
}

print_help() {
    cat <<EOF
Flamebaze Unified CLI

Usage:
  flamebaze <command> [args...]

Service Control:
  start   [all|<service>]     Start all or a specific service
  stop    [all|<service>]     Stop all or a specific service
  restart [all|<service>]     Restart all or a specific service
  status  [all|<service>]     Show status of all or a specific service
  logs    <service> [-f]      Show logs for a service (-f to follow)

Admin Management:
  admin create <username> [--role <role>]   Create an administrator account
  admin list                                List all administrators
  admin reset-password <username>           Reset an administrator's password

Maintenance:
  uninstall [--purge] [--yes]               Uninstall Flamebaze
  help                                      Show this help message

Services: console, auth, flamestore, storage, functions
EOF
}

validate_service() {
    case "$1" in
        console|auth|flamestore|storage|functions) ;;
        *)
            echo "Error: Unknown service '$1'. Valid services: console, auth, flamestore, storage, functions" >&2
            exit 1
            ;;
    esac
}

installed_services() {
    echo "console $(echo "$SERVICES" | tr ',' ' ')"
}

control_systemd() {
    action="$1"
    target="${2:-all}"

    if [ "$target" = "all" ]; then
        for svc in $(installed_services); do
            unit="flamebase-${svc}.service"
            if [ -f "/etc/systemd/system/${unit}" ]; then
                if [ "$action" = "status" ]; then
                    $SUDO systemctl --no-pager status "$unit" || true
                else
                    $SUDO systemctl "$action" "$unit"
                    echo "  ✓ ${action}: ${unit}"
                fi
            fi
        done
    else
        validate_service "$target"
        unit="flamebase-${target}.service"
        if [ ! -f "/etc/systemd/system/${unit}" ]; then
            echo "Error: Service '${target}' is not installed (${unit} not found)." >&2
            exit 1
        fi
        if [ "$action" = "status" ]; then
            $SUDO systemctl --no-pager status "$unit" || true
        else
            $SUDO systemctl "$action" "$unit"
            echo "  ✓ ${action}: ${unit}"
        fi
    fi
}

control_docker() {
    action="$1"
    target="${2:-all}"
    compose_file="${DOCKER_DIR}/docker-compose.yml"

    if [ ! -f "$compose_file" ]; then
        echo "Error: Docker Compose file not found at $compose_file" >&2
        exit 1
    fi

    if [ "$target" = "all" ]; then
        if [ "$action" = "status" ]; then
            docker compose -f "$compose_file" ps
        else
            docker compose -f "$compose_file" "$action"
        fi
    else
        validate_service "$target"
        if [ "$action" = "status" ]; then
            docker compose -f "$compose_file" ps "$target"
        else
            docker compose -f "$compose_file" "$action" "$target"
        fi
    fi
}

control_launchd() {
    action="$1"
    target="${2:-all}"

    if [ "$target" = "all" ]; then
        for svc in $(installed_services); do
            plist="${LAUNCH_AGENTS_DIR}/io.flamebaze.${svc}.plist"
            if [ -f "$plist" ]; then
                case "$action" in
                    start) launchctl load -w "$plist" ;;
                    stop) launchctl unload -w "$plist" ;;
                    restart)
                        launchctl unload -w "$plist" >/dev/null 2>&1 || true
                        launchctl load -w "$plist"
                        ;;
                    status) launchctl list | grep "io.flamebaze.${svc}" || echo "io.flamebaze.${svc}: stopped" ;;
                esac
            fi
        done
    else
        validate_service "$target"
        plist="${LAUNCH_AGENTS_DIR}/io.flamebaze.${target}.plist"
        if [ ! -f "$plist" ]; then
            echo "Error: Service '${target}' is not installed (${plist} not found)." >&2
            exit 1
        fi
        case "$action" in
            start) launchctl load -w "$plist" ;;
            stop) launchctl unload -w "$plist" ;;
            restart)
                launchctl unload -w "$plist" >/dev/null 2>&1 || true
                launchctl load -w "$plist"
                ;;
            status) launchctl list | grep "io.flamebaze.${target}" || echo "io.flamebaze.${target}: stopped" ;;
        esac
    fi
}

cmd_service() {
    action="$1"
    target="${2:-all}"

    if [ "$INSTALL_MODE" = "docker" ]; then
        control_docker "$action" "$target"
    elif [ "${INSTALL_OS:-linux}" = "darwin" ]; then
        control_launchd "$action" "$target"
    else
        control_systemd "$action" "$target"
    fi

    if [ "$action" = "start" ] || [ "$action" = "restart" ] || [ "$action" = "status" ]; then
        print_ports
    fi
}

cmd_logs() {
    if [ $# -lt 1 ]; then
        echo "Usage: flamebaze logs <service> [-f]" >&2
        exit 1
    fi
    svc="$1"
    shift
    validate_service "$svc"

    follow=""
    for arg in "$@"; do
        case "$arg" in
            -f|--follow) follow="-f" ;;
        esac
    done

    if [ "$INSTALL_MODE" = "docker" ]; then
        docker compose -f "${DOCKER_DIR}/docker-compose.yml" logs --tail 100 $follow "$svc"
    elif [ "${INSTALL_OS:-linux}" = "darwin" ]; then
        tail -n 100 $follow "${DATA_DIR}/logs/flamebase-${svc}.log"
    else
        $SUDO journalctl -u "flamebase-${svc}.service" -n 100 $follow
    fi
}

cmd_admin() {
    if [ $# -lt 1 ]; then
        echo "Usage: flamebaze admin <create|list|reset-password> [args...]" >&2
        exit 1
    fi

    if [ "$INSTALL_MODE" = "docker" ]; then
        docker compose -f "${DOCKER_DIR}/docker-compose.yml" exec console flamebase-console admin "$@"
    elif [ "${INSTALL_OS:-linux}" = "darwin" ]; then
        "${PREFIX}/flamebase-console" --config "${CONFIG_DIR}/config.toml" admin "$@"
    else
        if [ "$(id -un)" = "flamebase" ]; then
            "${PREFIX}/flamebase-console" --config "${CONFIG_DIR}/config.toml" admin "$@"
        elif command -v sudo >/dev/null 2>&1; then
            sudo -u flamebase "${PREFIX}/flamebase-console" --config "${CONFIG_DIR}/config.toml" admin "$@"
        else
            su -s /bin/sh flamebase -c "\"${PREFIX}/flamebase-console\" --config \"${CONFIG_DIR}/config.toml\" admin $*"
        fi
    fi
}

cmd_uninstall() {
    exec sh -c 'curl -fsSL "https://raw.githubusercontent.com/flamebaze/installer/main/install.sh" | sh -s -- --uninstall "$@"' _ "$@"
}

if [ $# -lt 1 ]; then
    print_help
    exit 0
fi

SUBCMD="$1"
shift

case "$SUBCMD" in
    start|stop|restart|status)
        cmd_service "$SUBCMD" "${1:-all}"
        ;;
    logs)
        cmd_logs "$@"
        ;;
    admin)
        cmd_admin "$@"
        ;;
    uninstall)
        cmd_uninstall "$@"
        ;;
    help|-h|--help)
        print_help
        ;;
    *)
        echo "Error: Unknown command '$SUBCMD'" >&2
        print_help
        exit 1
        ;;
esac
CLI_EOF
    $SUDO chmod 755 "${PREFIX}/flamebaze"
    log_info "Installed unified CLI at ${PREFIX}/flamebaze"
}

install_docker_mode() {
    log_info "Installing Flamebase in Docker Compose mode..."

    if ! command -v docker >/dev/null 2>&1; then
        log_error "Docker is not installed. Please install Docker before proceeding."
        exit 1
    fi

    TARGET_DIR="./flamebase"
    mkdir -p "$TARGET_DIR"

    cat <<EOF > "${TARGET_DIR}/.env"
COMPOSE_PROFILES=${SERVICES}
FLAMEBASE_DATA_DIR=/var/lib/flamebase
FLAMEBASE_CONSOLE_PORT=4000
FLAMEBASE_AUTH_PORT=9099
FLAMEBASE_FLAMESTORE_PORT=8080
FLAMEBASE_STORAGE_PORT=9199
FLAMEBASE_FUNCTIONS_PORT=5001
EOF

    curl -fsSL "https://raw.githubusercontent.com/flamebaze/installer/main/docker-compose.yml" -o "${TARGET_DIR}/docker-compose.yml"
    
    log_info "Launching Docker Compose containers..."
    (cd "$TARGET_DIR" && docker compose up -d)
}

print_summary() {
    printf "\n"
    log_info "============================================================"
    log_info " Flamebase Installation Complete!"
    log_info " Console URL: http://localhost:4000"
    log_info "============================================================"
    printf "\n"
    log_info "Services & Ports:"
    printf "  • console     http://localhost:4000             (:4000)\n"
    printf "  • auth        http://localhost:9099            (:9099)\n"
    printf "  • flamestore  http://localhost:8080            (:8080)\n"
    printf "  • storage     http://localhost:9199            (:9199)\n"
    printf "  • functions   http://localhost:5001            (:5001)\n"
    printf "\n"
    log_info "Manage services with: flamebaze <start|stop|restart|status|logs> [all|<service>]"
    printf "\n"
    log_warn "IMPORTANT: Zero default credentials exist."
    log_warn "Create your initial administrator account now:"
    printf "\n"

    CMD="flamebaze admin create admin"
    printf "  Command: %s\n\n" "$CMD"

    if [ $ASSUME_YES -eq 0 ] && [ -t 0 ]; then
        printf "Would you like to run this command now to create an admin? [y/N]: "
        read -r answer </dev/tty || answer="n"
        case "$answer" in
            y|Y|yes|YES)
                "${PREFIX}/flamebaze" admin create admin
                ;;
        esac
    fi
}

uninstall_flamebase() {
    if [ $PURGE -eq 1 ] && [ $ASSUME_YES -eq 0 ]; then
        printf "This will permanently delete Flamebase config (%s), data (%s / Docker volumes), and system user. Continue? [y/N]: " "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR"
        read -r confirm </dev/tty || confirm="n"
        case "$confirm" in
            y|Y|yes|YES) ;;
            *)
                log_info "Purge cancelled."
                exit 0
                ;;
        esac
    fi

    if [ "$MODE" = "docker" ] || { [ -z "$MODE" ] && [ -f "./flamebase/docker-compose.yml" ]; }; then
        log_info "Uninstalling Flamebase Docker deployment..."
        if [ $PURGE -eq 1 ]; then
            docker compose -f ./flamebase/docker-compose.yml down -v || true
            rm -rf ./flamebase
            $SUDO rm -f "${PREFIX}/flamebaze" "${DEFAULT_CONFIG_DIR}/install.env"
            log_info "Removed Docker containers, volumes, and ./flamebase directory."
        else
            docker compose -f ./flamebase/docker-compose.yml down || true
            $SUDO rm -f "${PREFIX}/flamebaze"
            log_info "Stopped Docker containers (volumes and ./flamebase preserved). Use --purge to remove data."
        fi
        return
    fi

    log_info "Uninstalling Flamebase binaries and services..."
    ALL_BINS="flamebase-console flamebase-auth flamebase-flamestore flamebase-storage flamebase-functions"

    if [ "$TARGET_OS" = "darwin" ]; then
        for bin in $ALL_BINS; do
            svc="${bin#flamebase-}"
            plist="${LAUNCH_AGENTS_DIR}/io.flamebaze.${svc}.plist"
            if [ -f "$plist" ]; then
                launchctl unload -w "$plist" >/dev/null 2>&1 || true
                rm -f "$plist"
            fi
        done
    elif command -v systemctl >/dev/null 2>&1; then
        for bin in $ALL_BINS; do
            $SUDO systemctl disable --now "${bin}.service" >/dev/null 2>&1 || true
            $SUDO rm -f "/etc/systemd/system/${bin}.service"
        done
        $SUDO systemctl daemon-reload || true
    fi

    for bin in $ALL_BINS flamebase-uninstall flamebaze; do
        $SUDO rm -f "${PREFIX}/${bin}"
    done

    if [ $PURGE -eq 1 ]; then
        $SUDO rm -rf "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR"
        if id -u flamebase >/dev/null 2>&1; then
            $SUDO userdel flamebase >/dev/null 2>&1 || true
        fi
        log_info "Flamebase uninstalled and all config, data, and system user removed."
    else
        log_info "Flamebase binaries and services removed. Config ($DEFAULT_CONFIG_DIR) and data ($DEFAULT_DATA_DIR) preserved."
        log_info "Re-run with --uninstall --purge to remove all config and data."
    fi
}

main() {
    detect_system
    parse_flags "$@"
    check_root
    if [ $UNINSTALL -eq 1 ]; then
        uninstall_flamebase
        exit 0
    fi
    prompt_interactive
    if [ "$MODE" = "docker" ]; then
        install_docker_mode
    else
        install_binary_mode
    fi
    install_cli
    print_summary
}

main "$@"
