#!/usr/bin/env bash
# Run with Bash and jq; all configuration and traffic data are temporary.
set -eu
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
source <(sed -e '/^main "\$@"$/d' -e 's|^readonly CONFIG_DIR=.*|readonly CONFIG_DIR="$fixture"|' port-traffic-dog.sh)
case "$(uname -s)" in MINGW*|MSYS*) jq() { command jq --binary "$@"; } ;; esac
if ! command -v flock >/dev/null; then flock() { :; }; fi
clear() { :; }
get_daily_total_traffic() { echo 0; }
collect_vps_traffic() { :; }
format_vps_traffic_line() { :; }
format_port_list() { :; }
get_port_monthly_usage() { echo 0; }

group='43201,49989'
range='8000-8003'
remark='香港 "Seednet", A\B'
cat > "$CONFIG_FILE" <<'JSON'
{"ports":{"00":{"remark":"VPS"},"80":{"enabled":true},"8000-8003":{"enabled":true},"43201,49989":{"remark":"old","enabled":true,"counter_key":"g1","quota":{"monthly_limit":"1T","enabled":true},"expiry":{"expire_date":"2030-01-01"}}},"global":{"billing_mode":"double"}}
JSON
cp "$CONFIG_FILE" "$fixture/before"
printf '%s\n' '{"g1":{"input":123,"output":456}}' > "$TRAFFIC_DATA_FILE"
cp "$TRAFFIC_DATA_FILE" "$fixture/traffic-before"

# Main menu -> monitoring -> edit -> third item in numeric order (the group).
(show_main_menu) > "$fixture/menu" <<< "$(printf '%s\n' 1 3 3 "$remark" 0 0)"
jq --arg p "$group" --arg r "$remark" '.ports[$p].remark = $r' "$fixture/before" > "$fixture/expected"
diff -u <(jq -S . "$fixture/expected") <(jq -S . "$CONFIG_FILE")
cmp "$fixture/traffic-before" "$TRAFFIC_DATA_FILE"
[[ "$(get_port_status_label "$group")" == *"[备注:$remark]"* ]]

# An existing item without a remark can be renamed and cleared.
edit_port_remark > /dev/null <<< $'2\nRange'
jq -e --arg p "$range" '.ports[$p].remark == "Range"' "$CONFIG_FILE" >/dev/null
edit_port_remark > /dev/null <<< $'2\n'
jq -e --arg p "$range" '(.ports[$p].remark // "") == ""' "$CONFIG_FILE" >/dev/null

cp "$CONFIG_FILE" "$fixture/unchanged"
for input in '0' '4' 'invalid' '1'; do
    edit_port_remark > /dev/null <<< "$input" || :
    cmp "$fixture/unchanged" "$CONFIG_FILE"
done

# Another process deletes the displayed group before this writer acquires the lock.
(
    flock() {
        jq --arg p "$group" 'del(.ports[$p])' "$CONFIG_FILE" > "$fixture/after-delete"
        mv "$fixture/after-delete" "$CONFIG_FILE"
    }
    edit_port_remark <<< $'3\nchanged' >/dev/null 2>&1 || :
)
jq -e --arg p "$group" '.ports | has($p) | not' "$CONFIG_FILE" >/dev/null
echo 'Port remark editing checks passed.'
