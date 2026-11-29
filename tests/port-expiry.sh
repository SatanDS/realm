#!/usr/bin/env bash
# Run with Bash, GNU date and jq. The firewall and crontab are local fixtures.
set -eu
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
source <(sed -e '/^main "\$@"$/d' -e 's|^readonly CONFIG_DIR=.*|readonly CONFIG_DIR="$fixture"|' port-traffic-dog.sh)
date() { command date -d "@$instant" "$@"; }
log_notification() { :; }
ensure_monitoring_state() { :; }
if ! command -v flock >/dev/null; then flock() { :; }; fi
before=1795967999      # 2026-11-29 23:59:59 Asia/Shanghai
midnight=1795968000    # 2026-11-30 00:00:00 Asia/Shanghai

# Let the real checker build the firewall transaction. Reject its first attempt.
(
    cat > "$CONFIG_FILE" <<'JSON'
{"nftables":{"family":"inet","table_name":"test"},"ports":{"443,8000-8002":{"counter_key":"group","enabled":true,"expiry":{"expire_date":"2026-11-30"}}}}
JSON
    nft() {
        case "$*" in
            'list table inet test') return 0 ;;
            '-f -')
                printf 'batch\n' >> "$fixture/attempts"
                cat > "$fixture/rules"
                [[ ! -f "$fixture/reject" ]] ;;
            *) return 1 ;;
        esac
    }
    instant=$midnight
    touch "$fixture/reject"
    if check_daily_expiry; then exit 1; fi
    [[ ! -f "$fixture/.expiry-checked-date" ]]
    rm "$fixture/reject"
    instant=$((midnight + 60))
    check_daily_expiry
    [[ "$(<"$fixture/.expiry-checked-date")" == 2026-11-30 ]]
    check_daily_expiry
    [[ $(wc -l < "$fixture/attempts") -eq 2 ]]
    for selector in 443 8000-8002; do
        for protocol in tcp udp; do
            for match in 'input dport' 'forward dport' 'output sport' 'forward sport'; do
                read -r chain direction <<< "$match"
                grep -Fxq "insert rule inet test $chain $protocol $direction $selector drop comment \"expiry_block_group\"" "$fixture/rules"
            done
        done
    done
    [[ $(grep -c '^insert rule' "$fixture/rules") -eq 16 ]]
)
rm "$fixture/.expiry-checked-date"

cat > "$CONFIG_FILE" <<'JSON'
{"nftables":{"family":"inet","table_name":"test"},"ports":{"443":{"counter_key":"443","enabled":true,"expiry":{"expire_date":"2026-11-30"}}}}
JSON
nft() {
    [[ "$1 $2" == 'list table' ]]
    if [[ -f "$fixture/blocked" ]]; then echo 'tcp dport 443 drop comment "expiry_block_443"'; fi
}
apply_expiry_block() { touch "$fixture/blocked"; }
remove_expiry_block() { rm -f "$fixture/blocked"; }
for TZ in UTC America/New_York Asia/Kathmandu; do
    export TZ
    instant=$before
    check_and_apply_expiry 443
    [[ ! -e "$fixture/blocked" && "$(get_port_status_label 443)" == *'[截止2026-11-30]'* ]]
    instant=$midnight
    check_and_apply_expiry 443
    [[ -e "$fixture/blocked" && "$(get_port_status_label 443)" == *'[已截止]'* ]]
done

cron_file="$fixture/crontab"
other_job='15 7 * * * /opt/unrelated'
old_job='5 0 * * * /opt/old --check-expiry # 端口流量狗截止日期检查'
printf '%s\n' "$other_job" "$old_job" > "$cron_file"
crontab() {
    if [[ "$1" == -l ]]; then cat "$cron_file"; else cp "$1" "$cron_file"; fi
}
setup_expiry_check_cron
setup_expiry_check_cron
grep -Fxq "$other_job" "$cron_file"
[[ $(grep -c '端口流量狗截止日期检查' "$cron_file") == 1 ]]
grep -Eq '^\* \* \* \* \* .*--check-expiry-daily' "$cron_file"

check_all_expiry() { printf '%s\n' "$(get_beijing_time +%F)" >> "$fixture/checks"; }
instant=$before
check_daily_expiry
check_daily_expiry
instant=$midnight
check_daily_expiry
check_daily_expiry
# No invocation at the next midnight. First tick after an outage must catch up.
instant=$((midnight + 2 * 86400 + 1200))
check_daily_expiry
printf '%s\n' 2026-11-29 2026-11-30 2026-12-02 > "$fixture/expected"
cmp "$fixture/expected" "$fixture/checks"
echo 'Shanghai expiry, cron migration and catch-up checks passed.'
