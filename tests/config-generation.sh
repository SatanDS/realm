#!/usr/bin/env bash
# Run with bash and jq. All rules and service calls stay inside the fixture.
set -eo pipefail
cd "$(dirname "$0")/.."
source lib/core.sh
source lib/rules.sh
source lib/realm.sh
source lib/ui.sh

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
CONFIG_DIR="$fixture"
CONFIG_PATH="$fixture/config.json"
RULES_DIR="$fixture/rules"
HEALTH_STATUS_FILE="$fixture/health.conf"
mkdir "$RULES_DIR"
svc_restart() { touch "$fixture/restarted"; }

cat > "$RULES_DIR/rule-7.conf" <<'RULE'
RULE_ID=7
RULE_NAME='TLS exit'
RULE_ROLE=2
ENABLED=true
LISTEN_PORT=8443
LISTEN_IP='::'
FORWARD_TARGET='2001:db8::10:443'
SECURITY_LEVEL=tls_ca
TLS_CERT_PATH='/certs/server "a"|b.crt'
TLS_KEY_PATH='/keys/a b.key'
PROTOCOL=tcp
PROXY_MODE=v1_both
MPTCP_MODE=accept
RULE
cat > "$RULES_DIR/rule-12.conf" <<'RULE'
RULE_ID=12
RULE_NAME='Legacy relay'
RULE_ROLE=1
ENABLED=true
LISTEN_IP=eth0
LISTEN_PORT=8053
REMOTE_HOST='192.0.2.1,192.0.2.2'
REMOTE_PORT=53
THROUGH_IP=eth1
BALANCE_MODE=roundrobin
SECURITY_LEVEL=standard
RULE
printf '%s\n' '{"network":{"accept_proxy":true},"endpoints":[]}' > "$CONFIG_PATH"
generate_realm_config >/dev/null
jq -e '
    .network.accept_proxy and
    (.endpoints | length == 2) and
    (.endpoints[] | select(.listen == "[::]:8443") |
        .remote == "[2001:db8::10]:443" and
        .listen_transport == "tls;cert=/certs/server \"a\"|b.crt;key=/keys/a b.key" and
        .network == {no_tcp:false, use_udp:false, accept_mptcp:true, send_proxy:true,
                     send_proxy_version:1, accept_proxy:true, accept_proxy_timeout:5}) and
    (.endpoints[] | select(.listen_interface == "eth0") |
        .listen == "0.0.0.0:8053" and .interface == "eth1" and .network == null and
        .remote == "192.0.2.1:53" and .extra_remotes == ["192.0.2.2:53"] and
        .balance == "roundrobin: 1, 1")
' "$CONFIG_PATH" >/dev/null

cp "$CONFIG_PATH" "$fixture/working.json"
printf '%s\n' 'REMOTE_PORT=70000' >> "$RULES_DIR/rule-12.conf"
if service_restart > "$fixture/error" 2>&1; then exit 1; fi
grep -q 'rule-12.conf' "$fixture/error"
cmp "$fixture/working.json" "$CONFIG_PATH"
test ! -e "$fixture/restarted"
if generate_complete_config '{' >/dev/null 2>&1; then exit 1; fi
cmp "$fixture/working.json" "$CONFIG_PATH"
test -f "$RULES_DIR/rule-7.conf"
printf 'Config generation checks passed.\n'
