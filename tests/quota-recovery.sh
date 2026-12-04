#!/usr/bin/env bash
# Verify recovery from installed nft snapshots; never access host firewall state.
set -eu
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
source <(sed -e '/^main "\$@"$/d' -e 's|^readonly CONFIG_DIR=.*|readonly CONFIG_DIR="$fixture"|' port-traffic-dog.sh)
case "$(uname -s)" in MINGW*|MSYS*) jq() { command jq --binary "$@"; }; esac
cat > "$CONFIG_FILE" <<'JSON'
{"ports":{"00":{"quota":{"enabled":true,"monthly_limit":"1T"}},"43201":{"billing_mode":"single","quota":{"enabled":true,"monthly_limit":"218GB"}},"80,8000-8001":{"counter_key":"g20","billing_mode":"double","quota":{"enabled":true,"monthly_limit":"1T"}},"9000":{},"9100":{"quota":{"enabled":false,"monthly_limit":"1T"}}}}
JSON
snapshot() {
    local chain port key dir proto copies
    for key in 43201 g20 9000 9100; do
        echo "counter port_${key}_out {"
        echo ' packets 100 bytes 234890000000'
        echo '}'
    done
    if [ "$1" != missing ]; then printf '%s\n' 'quota port_43201_quota {' ' over 218 gbytes' '}'; fi
    printf '%s\n' 'quota port_g20_quota {' ' over 1 tbytes' '}'
    for chain in input output forward; do
        echo "chain $chain {"
        if [ "$chain" = output ]; then
            for key in 43201 g20 9000 9100; do echo "tcp sport 43201 counter name \"port_${key}_out\""; done
        fi
        for port in 80 8000-8001 43201; do
            if [ "$port" = 43201 ]; then key=43201; copies=1; else key=g20; copies=2; fi
            for dir in sport dport; do
                [[ "$chain:$dir" == input:sport || "$chain:$dir" == output:dport ]] && continue
                if [ "$port" = 43201 ] && [[ "$dir" = dport || "$1" = missing ]]; then continue; fi
                for proto in tcp udp; do
                    for ((i=0; i<copies; i++)); do
                        if [[ "$1:$port:$dir:$proto:$chain:$i" = 'partial:8000-8001:sport:tcp:forward:1' ]]; then continue; fi
                        echo "$proto $dir $port quota name \"port_${key}_quota\" drop"
                    done
                done
            done
        done
        echo '}'
    done
}
restore_traffic_data_from_backup() { echo 'unexpected counter restore' >&2; return 1; }
restore_all_monitoring_rules() { echo 'unexpected full rule rebuild' >&2; return 1; }
apply_nftables_quota() { echo "$*" >> "$fixture/repairs"; }
: > "$fixture/repairs"
NFT_TABLE_CACHE=$(snapshot missing)
restore_monitoring_if_needed
[[ "$(<"$fixture/repairs")" = '43201 218GB' ]] || { echo 'missing quota was not repaired' >&2; exit 1; }
: > "$fixture/repairs"
NFT_TABLE_CACHE=$(snapshot partial)
restore_monitoring_if_needed
[[ "$(<"$fixture/repairs")" = '80,8000-8001 1T' ]]
: > "$fixture/repairs"
NFT_TABLE_CACHE=$(snapshot healthy)
restore_monitoring_if_needed
[[ ! -s "$fixture/repairs" ]]
NFT_TABLE_CACHE=$(snapshot missing)
apply_nftables_quota() { return 1; }
if restore_monitoring_if_needed; then echo 'repair failure was hidden' >&2; exit 1; fi
echo 'Quota recovery checks passed.'
