#!/usr/bin/env bash
# All update candidates and destinations live in a temporary directory.
set -eo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
source <(sed '/^case "${1:-}" in/,$d' xwPF.sh)
source lib/core.sh
source lib/ui.sh
base=https://raw.githubusercontent.com/SatanDS/realm/main
[[ "$REPO_RAW_URL" == "$base" ]]

(
    _update_sub_script() { [[ "$1" == "$base/${2##*/}" ]]; }
    download_speedtest_script
    download_failover_script
    download_realm_ocr_script
)

# Exercise the speed test's own updater in a subprocess. The candidate simply
# reports its version so a successful exec never launches a network test.
speed="$fixture/speedtest.sh"
remote="$fixture/remote.sh"
printf '%s\n' '#!/usr/bin/env bash' 'SCRIPT_VERSION="1.1.0"' 'echo installed-test-version' > "$remote"
cp speedtest.sh "$speed"
cp speedtest.sh "$fixture/original"
sed '/^main "\$@"$/d' speedtest.sh > "$fixture/functions.sh"
test_speed_update() {
    bash -c '
        source "${0%/*}/functions.sh"
        curl() {
            [[ "${!#}" == "$expected_speed_url" ]] || return 1
            cat "$candidate"
        }
        download_from_sources() {
            [[ "$1" == "$expected_speed_url" ]] && cp "$candidate" "$2"
        }
        sleep() { :; }
        manual_update_script
    ' "$speed" <<< y
}
export candidate="$remote" expected_speed_url="$base/speedtest.sh"
test_speed_update > "$fixture/result"
grep -Fxq installed-test-version "$fixture/result"
cmp "$speed" "$remote"
cp "$fixture/original" "$speed"
printf '%s\n' 'SCRIPT_VERSION="0.9.0"' > "$remote"
test_speed_update > "$fixture/result"
cmp "$speed" "$fixture/original"

(
    source <(sed -e '/^main "\$@"$/d' -e 's|^readonly CONFIG_DIR=.*|readonly CONFIG_DIR="$fixture/dog"|' port-traffic-dog.sh)
    [[ "$SCRIPT_URL" == "$base/port-traffic-dog.sh" ]]
    download_with_sources() {
        local module="${1##*/}"
        [[ "$1" == "$base/notifications/$module" ]] && cp "notifications/$module" "$2"
    }
    download_notification_modules
    for module in telegram webhook; do
        cmp "$CONFIG_DIR/notifications/$module.sh" "notifications/$module.sh"
    done
)
echo 'Update source checks passed.'
