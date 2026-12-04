#!/usr/bin/env bash
# On Linux run: sudo unshare --net bash tests/port-quota-linux.sh
set -euo pipefail
if [[ $(uname -s) != Linux || $(readlink /proc/self/ns/net) == "$(readlink /proc/1/ns/net)" ]]; then
    echo 'Skipping live nftables test outside an isolated Linux network namespace.'
    exit 0
fi
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
source <(sed -e '/^main "\$@"$/d' -e 's|^readonly CONFIG_DIR=.*|readonly CONFIG_DIR="$fixture"|' port-traffic-dog.sh)
printf '%s\n' '{"nftables":{"family":"inet","table_name":"test"},"ports":{"43201":{"billing_mode":"single","quota":{"enabled":true,"monthly_limit":"218GB"}}}}' > "$CONFIG_FILE"
ip link set lo up
nft -f - <<'NFT'
table inet test {
    counter port_43201_out { packets 1 bytes 252211214091; }
    chain input { type filter hook input priority 0; }
    chain forward { type filter hook forward priority 0; }
    chain output {
        type filter hook output priority 0;
        tcp sport 43201 counter name "port_43201_out"
        udp sport 43201 counter name "port_43201_out"
    }
}
NFT

probe() {
    python3 - "$1" <<'PY'
import socket
import sys

with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as receiver:
    sender.bind(("127.0.0.1", 43201))
    receiver.bind(("127.0.0.1", 0))
    receiver.settimeout(0.5)
    try:
        sender.sendto(b"probe", receiver.getsockname())
        observed = "received" if receiver.recv(32) == b"probe" else "unexpected"
    except (socket.timeout, PermissionError):
        observed = "dropped"
    assert observed == sys.argv[1], (observed, sys.argv[1])
PY
}

probe received
restore_monitoring_if_needed
probe dropped
nft list quota inet test port_43201_quota
apply_nftables_quota 43201 300GB
probe received
remove_nftables_quota 43201
probe received
echo 'Linux netfilter passed: traffic allowed, exhausted quota repaired, packet dropped, higher quota allowed.'
