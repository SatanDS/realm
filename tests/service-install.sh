#!/usr/bin/env bash
# Exercise installation and rule activation without using the host service manager.
set -eo pipefail
cd "$(dirname "$0")/.."
source lib/core.sh
source lib/rules.sh
source lib/realm.sh
source lib/ui.sh

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
INIT_SYSTEM=systemd
REALM_PATH="$fixture/bin/realm"
SYSTEMD_PATH="$fixture/realm.service"
CONFIG_DIR="$fixture/etc"
CONFIG_PATH="$CONFIG_DIR/config.json"
RULES_DIR="$CONFIG_DIR/rules"
HEALTH_STATUS_FILE="$CONFIG_DIR/health"
fixture_state="$fixture/state"
calls="$fixture/calls"
log="$fixture/install.log"

detect_virtualization() { echo fixture; }
get_latest_realm_version() { echo v2.9.6; }
systemctl() {
    local action="$1"
    echo "$action" >> "$calls"
    case "$action" in
        cat) [ -f "$SYSTEMD_PATH" ] && cat "$SYSTEMD_PATH" ;;
        daemon-reload) return 0 ;;
        enable) touch "$fixture/enabled" ;;
        is-enabled)
            if [ -f "$fixture/enabled" ]; then echo enabled; else echo disabled; return 1; fi ;;
        is-active) cat "$fixture_state"; grep -qx active "$fixture_state" ;;
        is-failed) grep -qx failed "$fixture_state" ;;
        reset-failed) if grep -qx failed "$fixture_state"; then echo inactive > "$fixture_state"; fi ;;
        stop) echo inactive > "$fixture_state" ;;
        start|restart)
            if [ -f "$fixture/reject-start" ]; then
                echo 'fixture: cannot start realm.service' >&2
                echo failed > "$fixture_state"
                return 1
            fi
            if jq -e '.endpoints | length > 0' "$CONFIG_PATH" >/dev/null; then
                echo active > "$fixture_state"
            else
                echo inactive > "$fixture_state"
            fi ;;
        status) cat "$fixture_state" ;;
        *) echo "Unexpected systemctl action $*" >&2; return 1 ;;
    esac
}
journalctl() { echo 'fixture journal'; }
no_start() { if grep -Eq '^(start|restart)$' "$calls"; then cat "$calls" >&2; return 1; fi; }
reinstall() { install_realm </dev/null > "$log" 2>&1 || { cat "$log" >&2; return 1; }; }

mkdir -p "$fixture/archive" "${REALM_PATH%/*}"
printf '#!/bin/sh\necho realm 2.9.6\n' > "$fixture/archive/realm"
chmod +x "$fixture/archive/realm"
tar -C "$fixture/archive" -czf "$fixture/core.tar.gz" realm
echo inactive > "$fixture_state"
install_realm <<< "$fixture/core.tar.gz" > "$log" 2>&1 || { cat "$log" >&2; exit 1; }
test -x "$REALM_PATH" && test -f "$fixture/enabled"
grep -qx 'Restart=on-failure' "$SYSTEMD_PATH"
jq -e '.endpoints == []' "$CONFIG_PATH" >/dev/null
grep -Eq '等待|添加.*规则' "$log"
no_start

# Recreate the failed state left by v2.3.5 using its generated unit layout.
sed -i 's/^Restart=on-failure$/Restart=always/' "$SYSTEMD_PATH"
echo failed > "$fixture_state"
rm "$fixture/enabled"
: > "$calls"
reinstall
grep -qx 'Restart=on-failure' "$SYSTEMD_PATH"
test -f "$fixture/enabled"
grep -qx reset-failed "$calls"
grep -qx inactive "$fixture_state"
no_start

mkdir -p "$RULES_DIR"
cat > "$RULES_DIR/rule-1.conf" <<'RULE'
RULE_ID=1
RULE_NAME=fixture
RULE_ROLE=1
ENABLED=true
LISTEN_IP=127.0.0.1
LISTEN_PORT=51423
REMOTE_HOST=127.0.0.1
REMOTE_PORT=51424
RULE
service_restart > "$log" 2>&1 || { cat "$log" >&2; exit 1; }
grep -qx active "$fixture_state"
jq -e '.endpoints | length == 1' "$CONFIG_PATH" >/dev/null

echo inactive > "$fixture_state"
: > "$calls"
reinstall
grep -qx inactive "$fixture_state"
no_start

touch "$fixture/reject-start"
if service_restart > "$log" 2>&1; then exit 1; fi
grep -q 'cannot start realm.service' "$log"
rm "$fixture/reject-start"

echo active > "$fixture_state"
rm "$RULES_DIR/rule-1.conf"
: > "$calls"
service_restart > "$log" 2>&1 || { cat "$log" >&2; exit 1; }
grep -qx inactive "$fixture_state"
jq -e '.endpoints == []' "$CONFIG_PATH" >/dev/null
no_start

printf '[Unit]\nDescription=custom realm\n[Service]\nExecStart=/opt/realm --custom\nRestart=always\n' > "$SYSTEMD_PATH"
cp "$SYSTEMD_PATH" "$fixture/custom.service"
reinstall
cmp "$fixture/custom.service" "$SYSTEMD_PATH"
echo 'Service installation and recovery checks passed.'
