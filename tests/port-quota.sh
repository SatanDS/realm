#!/usr/bin/env bash
# Stateful quota fixture; never calls the host firewall.
set -eu
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
source <(sed -e '/^main "\$@"$/d' -e 's|^readonly CONFIG_DIR=.*|readonly CONFIG_DIR="$fixture"|' port-traffic-dog.sh)
case "$(uname -s)" in MINGW*|MSYS*) jq() { command jq --binary "$@"; }; esac
if ! command -v flock >/dev/null; then flock() { :; }; fi
cat > "$CONFIG_FILE" <<'JSON'
{"nftables":{"family":"inet","table_name":"test"},"ports":{"43201":{"billing_mode":"single","quota":{"enabled":true,"monthly_limit":"218GB"}}}}
JSON
limit=$((218 * 1024 * 1024 * 1024))
cat > "$fixture/table" <<'NFT'
table inet test {
    counter port_43201_out {
        packets 12123 bytes 252211214091
    }
    chain output {
        tcp sport 43201 counter name "port_43201_out" # handle 42
        udp sport 43201 counter name "port_43201_out" # handle 43
    }
}
NFT
nft() {
    printf '%s\n' "$*" >> "$fixture/calls"
    case "$*" in
        *'list table inet test') cat "$fixture/table" ;;
        'list quota inet test port_43201_quota') grep -F 'quota port_43201_quota {' "$fixture/table" ;;
        '-f -')
            cat > "$fixture/batch"
            [[ ! -f "$fixture/reject" ]] || return 1
            # The kernel rejects a quota seeded beyond its limit (EINVAL).
            awk '/^add quota / { for (i=1; i<=NF; ++i) {
                if ($i == "over") limit_value=$(i+1)+0
                if ($i == "used" && $(i+1)+0 > limit_value) exit 1
            }}' "$fixture/batch"
            ;;
        *) return 1 ;;
    esac
}
apply_nftables_quota 43201 218GB
if [[ ! -s "$fixture/batch" ]]; then echo 'no quota transaction for already-exhausted port' >&2; exit 1; fi
grep -Eq "add quota inet test port_43201_quota .*over $limit bytes used $limit bytes" "$fixture/batch"
for proto in tcp udp; do
    for chain in output forward; do
        grep -Eq "^insert rule inet test $chain $proto sport 43201 quota name \"?port_43201_quota\"? drop" "$fixture/batch"
    done
done
[[ $(grep -c '^insert rule' "$fixture/batch") -eq 4 ]]
! grep -q '^delete ' "$fixture/batch" || exit 1

# Reproduce an existing named quota with handles on two chains. One similar
# quota and the unrelated accounting rule must survive replacement and removal.
cat > "$fixture/table" <<'NFT'
table inet test {
    counter port_43201_in {
        packets 10 bytes 1200
    }
    counter port_43201_out {
        packets 20 bytes 3500
    }
    quota port_43201_quota {
        over 218 gbytes used 4700 bytes
    }
    chain forward {
        tcp sport 43201 quota name "port_43201_quota" drop # handle 56
    }
    chain output {
        tcp sport 43201 quota name "port_43201_quota" drop # handle 50
        tcp sport 43201 counter name "port_43201_out" # handle 42
        tcp sport 43202 quota name "port_43202_quota" drop # handle 60
    }
}
NFT
jq '.ports["43201"].billing_mode = "double"' "$CONFIG_FILE" > "$fixture/config"
mv "$fixture/config" "$CONFIG_FILE"
apply_nftables_quota 43201 218GB
grep -Eq "add quota inet test port_43201_quota .*over $limit bytes used 4700 bytes" "$fixture/batch"
for proto in tcp udp; do
    for pair in 'input dport' 'forward dport' 'output sport' 'forward sport'; do
        read -r chain field <<< "$pair"
        [[ $(grep -Ec "^insert rule inet test $chain $proto $field 43201 quota name \"?port_43201_quota\"? drop" "$fixture/batch") -eq 2 ]]
    done
done
[[ $(grep -c '^insert rule' "$fixture/batch") -eq 16 ]]

remove_nftables_quota 43201
grep -Fxq 'delete rule inet test output handle 50' "$fixture/batch"
grep -Fxq 'delete rule inet test forward handle 56' "$fixture/batch"
grep -Fxq 'delete quota inet test port_43201_quota' "$fixture/batch"
[[ $(grep -c '^[[:alpha:]]' "$fixture/batch") -eq 3 ]]

: > "$fixture/calls"
touch "$fixture/reject"
if apply_nftables_quota 43201 218GB; then echo 'failed nft transaction reported success' >&2; exit 1; fi
[[ $(grep -cFx -- '-f -' "$fixture/calls") -eq 1 ]]
! grep -Eq '^(delete|insert|add) ' "$fixture/calls" || exit 1
echo 'Port quota checks passed.'
