#!/bin/sh
set -eu

REPO="flamebaze/flamebaze"
DEFAULT_PREFIX="/usr/local/bin"
DEFAULT_CONFIG_DIR="/etc/flamebase"
DEFAULT_DATA_DIR="/var/lib/flamebase"

SERVICES="auth,flamestore,storage,functions"
MODE=""
VERSION="latest"
PREFIX="$DEFAULT_PREFIX"
ASSUME_YES=0
UNINSTALL=0
PURGE=0
STORAGE_PROVIDER=""
STORAGE_MAX_GB=""
STORAGE_S3_ENDPOINT=""
STORAGE_S3_REGION=""
STORAGE_S3_BUCKET=""
STORAGE_S3_ACCESS_KEY=""
STORAGE_S3_SECRET_KEY=""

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
    if [ "$OS" != "Linux" ]; then
        log_error "Flamebase installer only supports Linux. Detected OS: $OS"
        exit 1
    fi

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
            --storage-provider)
                STORAGE_PROVIDER="$2"
                shift 2
                ;;
            --storage-max-gb)
                STORAGE_MAX_GB="$2"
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
  --storage-provider <type>  Storage backend: local, s3, or r2 (default: local)
  --storage-max-gb <gb>      Max local storage limit in GB (default: 10)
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

    case ",${SERVICES}," in
        *,storage,*)
            if [ -z "$STORAGE_PROVIDER" ]; then
                if [ $ASSUME_YES -eq 1 ]; then
                    STORAGE_PROVIDER="local"
                else
                    printf "Select storage provider [1=local, 2=s3, 3=r2] (default: 1): "
                    read -r sp_choice </dev/tty || sp_choice="1"
                    case "$sp_choice" in
                        2|s3) STORAGE_PROVIDER="s3" ;;
                        3|r2) STORAGE_PROVIDER="r2" ;;
                        *) STORAGE_PROVIDER="local" ;;
                    esac
                fi
            fi

            if [ "$STORAGE_PROVIDER" = "local" ]; then
                if [ -z "$STORAGE_MAX_GB" ]; then
                    if [ $ASSUME_YES -eq 1 ]; then
                        STORAGE_MAX_GB="10"
                    else
                        printf "Max local storage limit in GB (prevents filling 100%% of disk) [default: 10]: "
                        read -r max_gb </dev/tty || max_gb=""
                        STORAGE_MAX_GB="${max_gb:-10}"
                    fi
                fi
            elif [ "$STORAGE_PROVIDER" = "s3" ] || [ "$STORAGE_PROVIDER" = "r2" ]; then
                if [ $ASSUME_YES -eq 0 ]; then
                    if [ "$STORAGE_PROVIDER" = "r2" ]; then
                        printf "Cloudflare R2 Account ID or Endpoint URL: "
                        read -r r2_input </dev/tty || r2_input=""
                        case "$r2_input" in
                            http://*|https://*) STORAGE_S3_ENDPOINT="$r2_input" ;;
                            "") STORAGE_S3_ENDPOINT="" ;;
                            *) STORAGE_S3_ENDPOINT="https://${r2_input}.r2.cloudflarestorage.com" ;;
                        esac
                        STORAGE_S3_REGION="auto"
                    else
                        printf "S3 Endpoint URL (leave blank for AWS default): "
                        read -r STORAGE_S3_ENDPOINT </dev/tty || STORAGE_S3_ENDPOINT=""
                        printf "AWS Region [default: us-east-1]: "
                        read -r s3_reg </dev/tty || s3_reg=""
                        STORAGE_S3_REGION="${s3_reg:-us-east-1}"
                    fi
                    printf "Backing bucket name: "
                    read -r STORAGE_S3_BUCKET </dev/tty || STORAGE_S3_BUCKET=""
                    printf "Access Key ID: "
                    read -r STORAGE_S3_ACCESS_KEY </dev/tty || STORAGE_S3_ACCESS_KEY=""
                    printf "Secret Access Key: "
                    read -r STORAGE_S3_SECRET_KEY </dev/tty || STORAGE_S3_SECRET_KEY=""
                fi
            fi
            ;;
    esac

    STORAGE_PROVIDER="${STORAGE_PROVIDER:-local}"
    STORAGE_MAX_GB="${STORAGE_MAX_GB:-10}"
    STORAGE_MAX_BYTES="$((STORAGE_MAX_GB * 1073741824))"
}

install_binary_mode() {
    log_info "Installing Flamebase in standalone binary mode..."

    $SUDO mkdir -p "$PREFIX" "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR"

    if ! id -u flamebase >/dev/null 2>&1; then
        log_info "Creating dedicated system user: flamebase"
        $SUDO useradd --system --no-create-home --user-group --shell /sbin/nologin flamebase || true
    fi

    $SUDO chown -R flamebase:flamebase "$DEFAULT_DATA_DIR"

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
        ARCHIVE="${bin}-${TARGET_ARCH}-linux.tar.gz"
        log_info "Downloading ${ARCHIVE}..."
        curl -fsSL "${DOWNLOAD_URL}/${ARCHIVE}" -o "${TMP_DIR}/${ARCHIVE}"

        if [ -f "${TMP_DIR}/SHA256SUMS" ]; then
            (cd "$TMP_DIR" && grep "$ARCHIVE" SHA256SUMS | sha256sum -c - >/dev/null 2>&1) || {
                log_warn "Checksum verification bypassed for ${ARCHIVE}"
            }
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
provider = "${STORAGE_PROVIDER}"
max_storage_bytes = ${STORAGE_MAX_BYTES}
max_file_size_bytes = 104857600
min_free_disk_bytes = 1073741824

[functions]
host = "0.0.0.0"
port = 5001

[console]
host = "0.0.0.0"
port = 4000
admin_mode = "password"
EOF
        if [ "$STORAGE_PROVIDER" = "s3" ] || [ "$STORAGE_PROVIDER" = "r2" ]; then
            $SUDO tee -a "${DEFAULT_CONFIG_DIR}/config.toml" >/dev/null <<EOF

[storage.s3]
endpoint_url = "${STORAGE_S3_ENDPOINT}"
region = "${STORAGE_S3_REGION:-auto}"
bucket = "${STORAGE_S3_BUCKET}"
access_key_id = "${STORAGE_S3_ACCESS_KEY}"
secret_access_key = "${STORAGE_S3_SECRET_KEY}"
EOF
        fi
    fi

    if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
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
PREFIX="${PREFIX}"
CONFIG_DIR="${DEFAULT_CONFIG_DIR}"
DATA_DIR="${DEFAULT_DATA_DIR}"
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

cmd_service() {
    action="$1"
    target="${2:-all}"

    if [ "$INSTALL_MODE" = "docker" ]; then
        control_docker "$action" "$target"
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
FLAMEBAZE_STORAGE_PROVIDER=${STORAGE_PROVIDER}
FLAMEBAZE_STORAGE_MAX_BYTES=${STORAGE_MAX_BYTES}
FLAMEBAZE_STORAGE_S3_ENDPOINT=${STORAGE_S3_ENDPOINT}
FLAMEBAZE_STORAGE_S3_REGION=${STORAGE_S3_REGION:-auto}
FLAMEBAZE_STORAGE_S3_BUCKET=${STORAGE_S3_BUCKET}
FLAMEBAZE_STORAGE_S3_ACCESS_KEY=${STORAGE_S3_ACCESS_KEY}
FLAMEBAZE_STORAGE_S3_SECRET_KEY=${STORAGE_S3_SECRET_KEY}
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

    if command -v systemctl >/dev/null 2>&1; then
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
