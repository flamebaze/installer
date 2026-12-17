#!/bin/sh
set -eu

REPO="flamebaze/flamebaze"
DEFAULT_PREFIX="/usr/local/bin"
DEFAULT_CONFIG_DIR="/etc/flamebaze"
DEFAULT_DATA_DIR="/var/lib/flamebaze"
LAUNCH_AGENTS_DIR=""
TARGET_OS="linux"
ARCHIVE_SUFFIX="linux"

DEFAULT_SERVICES="auth,flamestore,storage,functions"
SERVICES=""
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
    if [ "$TARGET_OS" = "darwin" ]; then
        if [ -w "$PREFIX" ] || [ -w "$(dirname "$PREFIX")" ]; then
            SUDO=""
            return
        elif command -v sudo >/dev/null 2>&1; then
            SUDO="sudo"
        else
            SUDO=""
            return
        fi
    elif [ "$(id -u)" -ne 0 ]; then
        if command -v sudo >/dev/null 2>&1; then
            SUDO="sudo"
        else
            log_error "Root privileges are required. Please run with sudo or as root."
            exit 1
        fi
    else
        SUDO=""
        return
    fi

    if [ -n "$SUDO" ]; then
        tui_banner
        log_info "Administrator (sudo) privileges are required to install Flamebaze."
        if [ -r /dev/tty ]; then
            if ! sudo -v </dev/tty; then
                log_error "Failed to acquire sudo privileges."
                exit 1
            fi
        else
            if ! sudo -v; then
                log_error "Failed to acquire sudo privileges."
                exit 1
            fi
        fi
        printf "\n"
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
  --uninstall                Stop services and remove Flamebaze binaries (preserves config & data)
  --purge                    With --uninstall, also remove config, data, and system user
  --help, -h                 Display this help message
EOF
}

tui_has_tty() {
    [ -c /dev/tty ] && stty -g </dev/tty >/dev/null 2>&1
}

tui_read_key() {
    _saved_stty="$(stty -g </dev/tty 2>/dev/null)" || return 1
    stty -echo -icanon min 1 time 0 </dev/tty 2>/dev/null || return 1

    _hex="$(dd bs=1 count=1 </dev/tty 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    case "$_hex" in
        1b)
            _hex2="$(dd bs=1 count=1 </dev/tty 2>/dev/null | od -An -tx1 | tr -d ' \n')"
            case "$_hex2" in
                5b|4f)
                    _hex3="$(dd bs=1 count=1 </dev/tty 2>/dev/null | od -An -tx1 | tr -d ' \n')"
                    case "$_hex3" in
                        41) _key="UP" ;;
                        42) _key="DOWN" ;;
                        43) _key="RIGHT" ;;
                        44) _key="LEFT" ;;
                        *) _key="OTHER" ;;
                    esac
                    ;;
                *) _key="ESC" ;;
            esac
            ;;
        0a|0d|"") _key="ENTER" ;;
        20) _key="SPACE" ;;
        6b|4b) _key="UP" ;;
        6a|4a) _key="DOWN" ;;
        61|41) _key="ALL" ;;
        79|59) _key="YES" ;;
        6e|4e) _key="NO" ;;
        *) _key="OTHER" ;;
    esac

    stty "$_saved_stty" </dev/tty 2>/dev/null || true
}

tui_banner() {
    if [ "${_BANNER_SHOWN:-0}" -eq 1 ]; then
        return
    fi
    _BANNER_SHOWN=1
    printf "\n\033[1;36m  Flamebaze Installer\033[0m\n"
    printf "  \033[2mConfigure your Flamebaze installation\033[0m\n\n"
}

# tui_select <title> <default_idx> <label1|desc1> <label2|desc2> ...
# Sets TUI_SELECTED_INDEX (0-based)
tui_select() {
    _title="$1"
    _idx="$2"
    shift 2
    _count=$#

    printf "\033[1;36m?\033[0m \033[1m%s\033[0m \033[2m(↑/↓ move, Enter confirm)\033[0m\n" "$_title"
    printf "\033[?25l"

    _first_draw=1
    while true; do
        if [ $_first_draw -eq 0 ]; then
            printf "\033[%dA" "$_count"
        fi
        _first_draw=0

        _i=0
        for _opt in "$@"; do
            _label="${_opt%%|*}"
            _desc="${_opt#*|}"
            if [ "$_desc" = "$_opt" ]; then
                _desc=""
            fi
            printf "\r\033[2K"
            if [ $_i -eq $_idx ]; then
                printf "  \033[36m❯\033[0m \033[1;36m%-24s\033[0m \033[2m%s\033[0m\n" "$_label" "$_desc"
            else
                printf "    %-24s \033[2m%s\033[0m\n" "$_label" "$_desc"
            fi
            _i=$((_i + 1))
        done

        tui_read_key || { _key="ENTER"; }
        case "$_key" in
            UP)
                if [ $_idx -gt 0 ]; then
                    _idx=$((_idx - 1))
                else
                    _idx=$((_count - 1))
                fi
                ;;
            DOWN)
                if [ $_idx -lt $((_count - 1)) ]; then
                    _idx=$((_idx + 1))
                else
                    _idx=0
                fi
                ;;
            ENTER)
                break
                ;;
        esac
    done

    printf "\033[?25h"
    printf "\033[%dA" $((_count + 1))
    _i=0
    while [ $_i -le $_count ]; do
        printf "\r\033[2K\n"
        _i=$((_i + 1))
    done
    printf "\033[%dA" $((_count + 1))

    _i=0
    _chosen_label=""
    for _opt in "$@"; do
        if [ $_i -eq $_idx ]; then
            _chosen_label="${_opt%%|*}"
            break
        fi
        _i=$((_i + 1))
    done
    printf "\033[32m✓\033[0m \033[1m%s:\033[0m \033[36m%s\033[0m\n" "$_title" "$_chosen_label"
    TUI_SELECTED_INDEX=$_idx
}

# tui_confirm <question> <default_yes_0_or_1>
# Returns 0 for Yes, 1 for No
tui_confirm() {
    _q="$1"
    _def="$2"
    if [ "$_def" -eq 1 ]; then
        _start_idx=0
    else
        _start_idx=1
    fi

    if ! tui_has_tty; then
        [ "$_def" -eq 1 ]
        return $?
    fi

    _idx=$_start_idx
    printf "\033[1;36m?\033[0m \033[1m%s\033[0m \033[2m(←/→ or y/n, Enter confirm)\033[0m\n" "$_q"
    printf "\033[?25l"

    while true; do
        if [ $_idx -eq 0 ]; then
            printf "\r\033[2K  \033[36m❯ Yes\033[0m  /  \033[2mNo\033[0m"
        else
            printf "\r\033[2K  \033[2mYes\033[0m  /  \033[36m❯ No\033[0m"
        fi

        tui_read_key || { _key="ENTER"; }
        case "$_key" in
            LEFT)
                _idx=0
                ;;
            RIGHT)
                _idx=1
                ;;
            UP|DOWN|SPACE)
                _idx=$((1 - _idx))
                ;;
            YES)
                _idx=0
                break
                ;;
            NO)
                _idx=1
                break
                ;;
            ENTER)
                break
                ;;
        esac
    done

    printf "\033[?25h"
    printf "\033[1A\r\033[J"
    if [ $_idx -eq 0 ]; then
        printf "\033[32m✓\033[0m \033[1m%s:\033[0m \033[36mYes\033[0m\n" "$_q"
        return 0
    else
        printf "\033[32m✓\033[0m \033[1m%s:\033[0m \033[2mNo\033[0m\n" "$_q"
        return 1
    fi
}

# tui_multiselect_services
# All services are selected by default (recommended). Sets SERVICES.
tui_multiselect_services() {
    _title="Select services to enable (all selected by default - recommended)"
    _s0=1; _s1=1; _s2=1; _s3=1
    _idx=0
    _count=4

    printf "\033[1;36m?\033[0m \033[1m%s\033[0m\n" "$_title"
    printf "  \033[2m(↑/↓ move, Space toggle, a toggle all, Enter confirm)\033[0m\n"
    printf "\033[?25l"

    _first_draw=1
    while true; do
        if [ $_first_draw -eq 0 ]; then
            printf "\033[%dA" "$_count"
        fi
        _first_draw=0

        _i=0
        while [ $_i -lt $_count ]; do
            case $_i in
                0) _name="auth"; _desc="Authentication & user management (recommended)"; _sel=$_s0 ;;
                1) _name="flamestore"; _desc="Realtime document database (recommended)"; _sel=$_s1 ;;
                2) _name="storage"; _desc="Object & file storage (recommended)"; _sel=$_s2 ;;
                3) _name="functions"; _desc="Serverless edge functions (recommended)"; _sel=$_s3 ;;
            esac

            printf "\r\033[2K"
            if [ $_i -eq $_idx ]; then
                _ptr="\033[36m❯\033[0m"
                _nfmt="\033[1;36m%-13s\033[0m"
            else
                _ptr=" "
                _nfmt="%-13s"
            fi

            if [ "$_sel" -eq 1 ]; then
                _box="\033[32m◉\033[0m"
            else
                _box="\033[2m◯\033[0m"
            fi

            printf "  %b %b ${_nfmt} \033[2m%s\033[0m\n" "$_ptr" "$_box" "$_name" "$_desc"
            _i=$((_i + 1))
        done

        tui_read_key || { _key="ENTER"; }
        case "$_key" in
            UP)
                if [ $_idx -gt 0 ]; then
                    _idx=$((_idx - 1))
                else
                    _idx=$((_count - 1))
                fi
                ;;
            DOWN)
                if [ $_idx -lt $((_count - 1)) ]; then
                    _idx=$((_idx + 1))
                else
                    _idx=0
                fi
                ;;
            SPACE)
                case $_idx in
                    0) _s0=$((1 - _s0)) ;;
                    1) _s1=$((1 - _s1)) ;;
                    2) _s2=$((1 - _s2)) ;;
                    3) _s3=$((1 - _s3)) ;;
                esac
                ;;
            ALL)
                if [ $_s0 -eq 1 ] && [ $_s1 -eq 1 ] && [ $_s2 -eq 1 ] && [ $_s3 -eq 1 ]; then
                    _s0=0; _s1=0; _s2=0; _s3=0
                else
                    _s0=1; _s1=1; _s2=1; _s3=1
                fi
                ;;
            ENTER)
                break
                ;;
        esac
    done

    printf "\033[?25h"
    printf "\033[%dA" $((_count + 2))
    _i=0
    while [ $_i -le $((_count + 1)) ]; do
        printf "\r\033[2K\n"
        _i=$((_i + 1))
    done
    printf "\033[%dA" $((_count + 2))

    _res=""
    [ $_s0 -eq 1 ] && _res="${_res}auth,"
    [ $_s1 -eq 1 ] && _res="${_res}flamestore,"
    [ $_s2 -eq 1 ] && _res="${_res}storage,"
    [ $_s3 -eq 1 ] && _res="${_res}functions,"
    SERVICES="${_res%,}"

    if [ -n "$SERVICES" ]; then
        printf "\033[32m✓\033[0m \033[1mServices enabled:\033[0m \033[36m%s\033[0m\n" "$SERVICES"
    else
        printf "\033[32m✓\033[0m \033[1mServices enabled:\033[0m \033[2mnone (console only)\033[0m\n"
    fi
}

get_free_disk_gb() {
    _probe="$DEFAULT_DATA_DIR"
    while [ ! -d "$_probe" ] && [ "$_probe" != "/" ]; do
        _probe="$(dirname "$_probe")"
    done
    [ -d "$_probe" ] || _probe="/"
    _avail_kb="$(df -Pk "$_probe" 2>/dev/null | awk 'NR==2 {print $4}')"
    case "$_avail_kb" in
        ''|*[!0-9]*) echo "" ;;
        *) echo "$((_avail_kb / 1048576))" ;;
    esac
}

prompt_storage_config() {
    case ",${SERVICES}," in
        *,storage,*)
            if [ -z "$STORAGE_PROVIDER" ]; then
                if [ $ASSUME_YES -eq 1 ] || ! tui_has_tty; then
                    STORAGE_PROVIDER="local"
                else
                    tui_select "Select storage provider" 0 \
                        "Local Filesystem (Recommended)|Store objects on host disk with a safe GB cap" \
                        "AWS S3|Store objects in an Amazon S3 bucket" \
                        "Cloudflare R2|Store objects in Cloudflare R2 (S3-compatible)"
                    case "$TUI_SELECTED_INDEX" in
                        1) STORAGE_PROVIDER="s3" ;;
                        2) STORAGE_PROVIDER="r2" ;;
                        *) STORAGE_PROVIDER="local" ;;
                    esac
                fi
            fi

            if [ "$STORAGE_PROVIDER" = "local" ]; then
                if [ -z "$STORAGE_MAX_GB" ]; then
                    _free_gb="$(get_free_disk_gb)"
                    _safe_max=10
                    if [ -n "$_free_gb" ]; then
                        _safe_max="$((_free_gb - 1))"
                        [ "$_safe_max" -lt 1 ] && _safe_max=1
                        [ "$_safe_max" -gt 10 ] && _safe_max=10
                    fi

                    if [ $ASSUME_YES -eq 1 ] || ! tui_has_tty; then
                        STORAGE_MAX_GB="$_safe_max"
                    else
                        if [ -n "$_free_gb" ]; then
                            _limit_title="Select max local storage limit (${_free_gb} GB free on disk)"
                        else
                            _limit_title="Select max local storage limit (prevents filling 100% of disk)"
                        fi

                        # Only offer presets strictly below available free space (leaving >= 1 GB free)
                        _max_preset="${_free_gb:-999999}"
                        _opt_vals=""
                        set --
                        if [ "$_max_preset" -le 5 ]; then
                            set -- "$@" "1 GB|Minimal cap"
                            _opt_vals="${_opt_vals} 1"
                            if [ "$_safe_max" -gt 1 ]; then
                                set -- "$@" "${_safe_max} GB (Recommended)|Leaves 1 GB free on disk"
                                _opt_vals="${_opt_vals} ${_safe_max}"
                            fi
                        else
                            for _p in 5 10 25 50; do
                                if [ "$_p" -lt "$_max_preset" ]; then
                                    if [ "$_p" -eq "$_safe_max" ]; then
                                        set -- "$@" "${_p} GB (Recommended)|Balanced default cap"
                                    elif [ "$_p" -eq 5 ]; then
                                        set -- "$@" "5 GB|Lightweight / small VPS"
                                    elif [ "$_p" -eq 10 ]; then
                                        set -- "$@" "10 GB|Standard workloads"
                                    elif [ "$_p" -eq 25 ]; then
                                        set -- "$@" "25 GB|Medium workloads"
                                    else
                                        set -- "$@" "50 GB|Large workloads"
                                    fi
                                    _opt_vals="${_opt_vals} ${_p}"
                                fi
                            done
                        fi
                        set -- "$@" "Custom|Enter custom limit in GB"
                        _opt_vals="${_opt_vals} custom"

                        # Pick default index matching $_safe_max (or 0)
                        _def_idx=0
                        _i=0
                        for _v in $_opt_vals; do
                            if [ "$_v" = "$_safe_max" ]; then
                                _def_idx="$_i"
                                break
                            fi
                            _i=$((_i + 1))
                        done

                        tui_select "$_limit_title" "$_def_idx" "$@"

                        _chosen="custom"
                        _i=0
                        for _v in $_opt_vals; do
                            if [ "$_i" -eq "$TUI_SELECTED_INDEX" ]; then
                                _chosen="$_v"
                                break
                            fi
                            _i=$((_i + 1))
                        done

                        if [ "$_chosen" = "custom" ]; then
                            printf "\033[36m?\033[0m \033[1mMax local storage limit in GB\033[0m%s [default: %s]: " "${_free_gb:+ (${_free_gb} GB free)}" "$_safe_max"
                            read -r max_gb </dev/tty || max_gb=""
                            case "$max_gb" in
                                ''|*[!0-9]*) STORAGE_MAX_GB="$_safe_max" ;;
                                *)
                                    if [ -n "$_free_gb" ] && [ "$max_gb" -ge "$_free_gb" ] && [ "$_free_gb" -gt 1 ]; then
                                        log_warn "Requested ${max_gb} GB exceeds safe free space; clamping to ${_safe_max} GB."
                                        STORAGE_MAX_GB="$_safe_max"
                                    else
                                        STORAGE_MAX_GB="$max_gb"
                                    fi
                                    ;;
                            esac
                        else
                            STORAGE_MAX_GB="$_chosen"
                        fi
                    fi
                fi
            elif [ "$STORAGE_PROVIDER" = "s3" ] || [ "$STORAGE_PROVIDER" = "r2" ]; then
                if [ $ASSUME_YES -eq 0 ] && tui_has_tty; then
                    if [ "$STORAGE_PROVIDER" = "r2" ]; then
                        printf "\033[36m?\033[0m \033[1mCloudflare R2 Account ID or Endpoint URL:\033[0m "
                        read -r r2_input </dev/tty || r2_input=""
                        case "$r2_input" in
                            http://*|https://*) STORAGE_S3_ENDPOINT="$r2_input" ;;
                            "") STORAGE_S3_ENDPOINT="" ;;
                            *) STORAGE_S3_ENDPOINT="https://${r2_input}.r2.cloudflarestorage.com" ;;
                        esac
                        STORAGE_S3_REGION="auto"
                    else
                        printf "\033[36m?\033[0m \033[1mS3 Endpoint URL\033[0m (leave blank for AWS default): "
                        read -r STORAGE_S3_ENDPOINT </dev/tty || STORAGE_S3_ENDPOINT=""
                        printf "\033[36m?\033[0m \033[1mAWS Region\033[0m [default: us-east-1]: "
                        read -r s3_reg </dev/tty || s3_reg=""
                        STORAGE_S3_REGION="${s3_reg:-us-east-1}"
                    fi
                    printf "\033[36m?\033[0m \033[1mBacking bucket name:\033[0m "
                    read -r STORAGE_S3_BUCKET </dev/tty || STORAGE_S3_BUCKET=""
                    printf "\033[36m?\033[0m \033[1mAccess Key ID:\033[0m "
                    read -r STORAGE_S3_ACCESS_KEY </dev/tty || STORAGE_S3_ACCESS_KEY=""
                    printf "\033[36m?\033[0m \033[1mSecret Access Key:\033[0m "
                    read -r STORAGE_S3_SECRET_KEY </dev/tty || STORAGE_S3_SECRET_KEY=""
                fi
            fi
            ;;
    esac

    STORAGE_PROVIDER="${STORAGE_PROVIDER:-local}"
    STORAGE_MAX_GB="${STORAGE_MAX_GB:-10}"
    STORAGE_MAX_BYTES="$((STORAGE_MAX_GB * 1073741824))"
}

prompt_interactive() {
    if [ $ASSUME_YES -eq 1 ] || ! tui_has_tty; then
        [ -z "$MODE" ] && MODE="binary"
        [ -z "$SERVICES" ] && SERVICES="$DEFAULT_SERVICES"
        prompt_storage_config
        return
    fi

    if [ -z "$MODE" ] || [ -z "$SERVICES" ]; then
        tui_banner
    fi

    if [ -z "$MODE" ]; then
        tui_select "Select installation mode" 0 \
            "Binary (Recommended)|Standalone systemd services" \
            "Docker|Docker Compose container stack"
        case "$TUI_SELECTED_INDEX" in
            1) MODE="docker" ;;
            *) MODE="binary" ;;
        esac
    fi

    if [ -z "$SERVICES" ]; then
        tui_multiselect_services
    fi
    prompt_storage_config
    printf "\n"
}

install_binary_mode() {
    log_info "Installing Flamebaze in standalone binary mode..."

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
    if ! id -u flamebaze >/dev/null 2>&1; then
        log_info "Creating dedicated system user: flamebaze"
        $SUDO useradd --system --no-create-home --user-group --shell /sbin/nologin flamebaze || true
    fi

    $SUDO chown -R flamebaze:flamebaze "$DEFAULT_DATA_DIR"

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    BASE_URL="https://github.com/${REPO}/releases"
    if [ "$VERSION" = "latest" ]; then
        DOWNLOAD_URL="${BASE_URL}/latest/download"
    else
        DOWNLOAD_URL="${BASE_URL}/download/${VERSION}"
    fi

    BINS_TO_DOWNLOAD="flamebaze-console"
    OLD_IFS="$IFS"
    IFS=','
    for svc in $SERVICES; do
        svc_trimmed="$(echo "$svc" | tr -d ' ')"
        case "$svc_trimmed" in
            auth) BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebaze-auth" ;;
            flamestore) BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebaze-flamestore" ;;
            storage) BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebaze-storage" ;;
            functions)
                BINS_TO_DOWNLOAD="$BINS_TO_DOWNLOAD flamebaze-functions"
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
        EXTRACTED_BIN="${bin}"
        log_info "Downloading ${ARCHIVE}..."
        if ! curl -fsSL "${DOWNLOAD_URL}/${ARCHIVE}" -o "${TMP_DIR}/${ARCHIVE}" 2>/dev/null; then
            LEGACY_BIN="flamebase-${bin#flamebaze-}"
            LEGACY_ARCHIVE="${LEGACY_BIN}-${ARCHIVE_SUFFIX}.tar.gz"
            log_warn "${ARCHIVE} not found, trying legacy asset ${LEGACY_ARCHIVE}..."
            curl -fsSL "${DOWNLOAD_URL}/${LEGACY_ARCHIVE}" -o "${TMP_DIR}/${LEGACY_ARCHIVE}"
            ARCHIVE="${LEGACY_ARCHIVE}"
            EXTRACTED_BIN="${LEGACY_BIN}"
        fi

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
        $SUDO install -m 755 "${TMP_DIR}/${EXTRACTED_BIN}" "${PREFIX}/${bin}"
        log_info "Installed ${PREFIX}/${bin}"
    done

    if [ ! -f "${DEFAULT_CONFIG_DIR}/config.toml" ]; then
        log_info "Writing default configuration to ${DEFAULT_CONFIG_DIR}/config.toml"
        $SUDO tee "${DEFAULT_CONFIG_DIR}/config.toml" >/dev/null <<EOF
[general]
data_dir = "${DEFAULT_DATA_DIR}"
environment = "production"
log_level = "info"

[auth]
host = "0.0.0.0"
port = 9099
enabled = true

[flamestore]
host = "0.0.0.0"
port = 8080
enabled = true

[storage]
host = "0.0.0.0"
port = 9199
provider = "${STORAGE_PROVIDER}"
max_storage_bytes = ${STORAGE_MAX_BYTES}
max_file_size_bytes = 104857600
min_free_disk_bytes = 1073741824
enabled = true

[functions]
host = "0.0.0.0"
port = 5001
enabled = true

[console]
host = "0.0.0.0"
port = 4000
admin_mode = "password"
secure_cookie = false
session_ttl_secs = 86400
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
Description=Flamebaze ${bin} service
After=network.target

[Service]
Type=simple
User=flamebaze
Group=flamebaze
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
            $SUDO systemctl enable "${bin}.service" >/dev/null 2>&1 || true
            $SUDO systemctl restart "${bin}.service" || true
            log_info "Started service ${bin}.service"
        done
    fi
}

install_cli() {
    $SUDO mkdir -p "$PREFIX" "$DEFAULT_CONFIG_DIR"

    DOCKER_ABS_DIR=""
    if [ "$MODE" = "docker" ] && [ -d "./flamebaze" ]; then
        DOCKER_ABS_DIR="$(cd ./flamebaze && pwd)"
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

CONFIG_DIR="${FLAMEBAZE_CONFIG_DIR:-/etc/flamebaze}"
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
            unit="flamebaze-${svc}.service"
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
        unit="flamebaze-${target}.service"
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
        $SUDO journalctl -u "flamebaze-${svc}.service" -n 100 $follow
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
        docker compose -f "${DOCKER_DIR}/docker-compose.yml" exec console flamebaze-console admin "$@"
    else
        if [ "$(id -un)" = "flamebaze" ]; then
            "${PREFIX}/flamebaze-console" --config "${CONFIG_DIR}/config.toml" admin "$@"
        elif command -v sudo >/dev/null 2>&1; then
            sudo -u flamebaze "${PREFIX}/flamebaze-console" --config "${CONFIG_DIR}/config.toml" admin "$@"
        else
            su -s /bin/sh flamebaze -c "\"${PREFIX}/flamebaze-console\" --config \"${CONFIG_DIR}/config.toml\" admin $*"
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
    log_info "Installing Flamebaze in Docker Compose mode..."

    if ! command -v docker >/dev/null 2>&1; then
        log_error "Docker is not installed. Please install Docker before proceeding."
        exit 1
    fi

    TARGET_DIR="./flamebaze"
    mkdir -p "$TARGET_DIR"

    cat <<EOF > "${TARGET_DIR}/.env"
COMPOSE_PROFILES=${SERVICES}
FLAMEBAZE_DATA_DIR=/var/lib/flamebase
FLAMEBAZE_CONSOLE_PORT=4000
FLAMEBAZE_AUTH_PORT=9099
FLAMEBAZE_FLAMESTORE_PORT=8080
FLAMEBAZE_STORAGE_PORT=9199
FLAMEBAZE_FUNCTIONS_PORT=5001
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
    log_info " Flamebaze Installation Complete!"
    log_info " Console URL: http://localhost:4000"
    log_info "============================================================"
    printf "\n"
    log_info "Services & Ports:"
    printf "  • console     http://localhost:4000            (:4000)\n"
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

    if [ $ASSUME_YES -eq 0 ] && tui_has_tty; then
        _default_create_admin=1
        if [ "$MODE" = "binary" ] && [ -f "${DEFAULT_DATA_DIR}/flamebaze.db" ] && command -v sqlite3 >/dev/null 2>&1; then
            _admin_count="$(sqlite3 "${DEFAULT_DATA_DIR}/flamebaze.db" "SELECT COUNT(*) FROM admins;" 2>/dev/null || echo 0)"
            if [ "${_admin_count:-0}" -gt 0 ] 2>/dev/null; then
                _default_create_admin=0
            fi
        fi
        if tui_confirm "Would you like to run this command now to create an admin?" "$_default_create_admin"; then
            "${PREFIX}/flamebaze" admin create admin
        fi
    fi
}

uninstall_flamebaze() {
    if [ $PURGE -eq 1 ] && [ $ASSUME_YES -eq 0 ]; then
        printf "This will permanently delete Flamebaze config (%s), data (%s / Docker volumes), and system user. Continue? [y/N]: " "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR"
        read -r confirm </dev/tty || confirm="n"
        case "$confirm" in
            y|Y|yes|YES) ;;
            *)
                log_info "Purge cancelled."
                exit 0
                ;;
        esac
    fi

    if [ "$MODE" = "docker" ] || { [ -z "$MODE" ] && [ -f "./flamebaze/docker-compose.yml" ]; }; then
        log_info "Uninstalling Flamebaze Docker deployment..."
        if [ $PURGE -eq 1 ]; then
            docker compose -f ./flamebaze/docker-compose.yml down -v || true
            rm -rf ./flamebaze
            $SUDO rm -f "${PREFIX}/flamebaze" "${DEFAULT_CONFIG_DIR}/install.env"
            log_info "Removed Docker containers, volumes, and ./flamebaze directory."
        else
            docker compose -f ./flamebaze/docker-compose.yml down || true
            $SUDO rm -f "${PREFIX}/flamebaze"
            log_info "Stopped Docker containers (volumes and ./flamebaze preserved). Use --purge to remove data."
        fi
        return
    fi

    log_info "Uninstalling Flamebaze binaries and services..."
    ALL_BINS="flamebaze-console flamebaze-auth flamebaze-flamestore flamebaze-storage flamebaze-functions"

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

    for bin in $ALL_BINS flamebaze-uninstall flamebaze; do
        $SUDO rm -f "${PREFIX}/${bin}"
    done

    if [ $PURGE -eq 1 ]; then
        $SUDO rm -rf "$DEFAULT_CONFIG_DIR" "$DEFAULT_DATA_DIR"
        if id -u flamebaze >/dev/null 2>&1; then
            $SUDO userdel flamebaze >/dev/null 2>&1 || true
        fi
        log_info "Flamebaze uninstalled and all config, data, and system user removed."
    else
        log_info "Flamebaze binaries and services removed. Config ($DEFAULT_CONFIG_DIR) and data ($DEFAULT_DATA_DIR) preserved."
        log_info "Re-run with --uninstall --purge to remove all config and data."
    fi
}

main() {
    detect_system
    parse_flags "$@"
    check_root
    if [ $UNINSTALL -eq 1 ]; then
        uninstall_flamebaze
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
