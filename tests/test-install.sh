#!/bin/sh
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_SH="$SCRIPT_DIR/../install.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

assert_contains() {
    haystack="$1"
    needle="$2"
    msg="$3"
    if ! printf "%s" "$haystack" | grep -qF -- "$needle"; then
        echo "FAIL: $msg (expected to find '$needle' in '$haystack')" >&2
        exit 1
    fi
}

echo "1. Testing installer syntax..."
sh -n "$INSTALL_SH"
echo "   OK"

echo "2. Testing installer --help output..."
HELP_OUT="$(sh "$INSTALL_SH" --help)"
assert_contains "$HELP_OUT" "--mode" "help mentions --mode"
assert_contains "$HELP_OUT" "--services" "help mentions --services"
assert_contains "$HELP_OUT" "--uninstall" "help mentions --uninstall"
echo "   OK"

echo "3. Testing unknown flag rejection..."
if sh "$INSTALL_SH" --does-not-exist >/dev/null 2>&1; then
    echo "FAIL: expected unknown flag to exit non-zero" >&2
    exit 1
fi
echo "   OK"

echo "4. Extracting and syntax-checking embedded flamebaze CLI..."
CLI_BIN="$TMP_ROOT/flamebaze"
sed -n "/^cat/d; /^    \$SUDO tee \"\${PREFIX}\/flamebaze\"/,/^CLI_EOF$/p" "$INSTALL_SH" | sed '1d;$d' > "$CLI_BIN"
chmod +x "$CLI_BIN"
sh -n "$CLI_BIN"
echo "   OK"

# Set up mock binaries and temp config
MOCK_BIN="$TMP_ROOT/bin"
MOCK_LOG="$TMP_ROOT/mock.log"
DOCKER_DIR="$TMP_ROOT/docker"
CFG_DIR="$TMP_ROOT/cfg"
mkdir -p "$MOCK_BIN" "$DOCKER_DIR" "$CFG_DIR"
touch "$DOCKER_DIR/docker-compose.yml"

cat > "$MOCK_BIN/docker" <<EOF
#!/bin/sh
echo "docker \$*" >> "$MOCK_LOG"
EOF
chmod +x "$MOCK_BIN/docker"

cat > "$MOCK_BIN/sudo" <<EOF
#!/bin/sh
"\$@"
EOF
chmod +x "$MOCK_BIN/sudo"

cat > "$MOCK_BIN/systemctl" <<EOF
#!/bin/sh
echo "systemctl \$*" >> "$MOCK_LOG"
EOF
chmod +x "$MOCK_BIN/systemctl"

export PATH="$MOCK_BIN:$PATH"
export FLAMEBAZE_CONFIG_DIR="$CFG_DIR"

echo "5. Testing flamebaze CLI missing install.env error..."
if "$CLI_BIN" status >/dev/null 2>&1; then
    echo "FAIL: expected missing install.env to fail" >&2
    exit 1
fi
echo "   OK"

cat > "$CFG_DIR/install.env" <<EOF
INSTALL_MODE="docker"
PREFIX="$MOCK_BIN"
CONFIG_DIR="$CFG_DIR"
DATA_DIR="$TMP_ROOT/data"
DOCKER_DIR="$DOCKER_DIR"
SERVICES="auth,flamestore,storage,functions"
EOF

echo "6. Testing flamebaze CLI help and unknown subcommand..."
CLI_HELP="$("$CLI_BIN" help)"
assert_contains "$CLI_HELP" "Flamebaze Unified CLI" "CLI help header"
if "$CLI_BIN" boguscmd >/dev/null 2>&1; then
    echo "FAIL: expected unknown subcommand to fail" >&2
    exit 1
fi
echo "   OK"

echo "7. Testing flamebaze CLI invalid service rejection..."
if "$CLI_BIN" start nonexistent_svc >/dev/null 2>&1; then
    echo "FAIL: expected invalid service name to fail" >&2
    exit 1
fi
echo "   OK"

echo "8. Testing flamebaze CLI service control in docker mode..."
: > "$MOCK_LOG"
"$CLI_BIN" start >/dev/null
"$CLI_BIN" stop storage >/dev/null
"$CLI_BIN" restart flamestore >/dev/null
"$CLI_BIN" status all >/dev/null
"$CLI_BIN" logs functions -f >/dev/null
"$CLI_BIN" admin create alice --role owner >/dev/null
"$CLI_BIN" admin list >/dev/null
"$CLI_BIN" admin reset-password alice >/dev/null

LOG_CONTENT="$(cat "$MOCK_LOG")"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml start" "docker start all"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml stop storage" "docker stop storage"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml restart flamestore" "docker restart flamestore"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml ps" "docker status all"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml logs --tail 100 -f functions" "docker logs -f"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml exec console flamebase-console admin create alice --role owner" "docker admin create"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml exec console flamebase-console admin list" "docker admin list"
assert_contains "$LOG_CONTENT" "docker compose -f $DOCKER_DIR/docker-compose.yml exec console flamebase-console admin reset-password alice" "docker admin reset-password"
echo "   OK"

echo "9. Testing flamebaze CLI binary mode invalid service error..."
cat > "$CFG_DIR/install.env" <<EOF
INSTALL_MODE="binary"
PREFIX="$MOCK_BIN"
CONFIG_DIR="$CFG_DIR"
DATA_DIR="$TMP_ROOT/data"
DOCKER_DIR=""
SERVICES="auth"
EOF
if "$CLI_BIN" status nonexistent_svc >/dev/null 2>&1; then
    echo "FAIL: expected invalid service in binary mode to fail" >&2
    exit 1
fi
echo "   OK"

echo "All installer & CLI behavioral tests passed!"
