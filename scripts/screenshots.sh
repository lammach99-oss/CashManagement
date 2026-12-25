#!/usr/bin/env bash
set -euo pipefail

udid=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys

choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    # Device-specific runtimes add a suffix after the version numbers.
    parsed = re.search(r"\.iOS-(\d+(?:-\d+)*)(?:-|$)", runtime)
    if not parsed:
        continue
    version = tuple(map(int, parsed[1].split("-")))
    for device in devices:
        match = re.fullmatch(r"iPhone (\d+) Pro Max", device["name"])
        if match:
            model = int(match[1])
            choices.append((model == 18, model, version, device["udid"]))
if not choices:
    sys.exit("No available iPhone Pro Max simulator")
print(max(choices)[-1])
')

ipad_udid=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys

choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    parsed = re.search(r"\.iOS-(\d+(?:-\d+)*)(?:-|$)", runtime)
    if not parsed:
        continue
    version = tuple(map(int, parsed[1].split("-")))
    for device in devices:
        name = device["name"]
        if not name.startswith("iPad"):
            continue
        is_11 = "11-inch" in name
        is_pro = "iPad Pro" in name
        is_air = "iPad Air" in name
        tier = (
            3 if (is_11 and is_pro) else
            2 if (is_11 and is_air) else
            1 if (is_pro or is_air) else
            0
        )
        m_match = re.search(r"\(M(\d+)\)", name)
        gen_match = re.search(r"\((\d+)(?:st|nd|rd|th) generation\)", name)
        chip_rank = (1, int(m_match[1])) if m_match else (0, int(gen_match[1]) if gen_match else 0)
        choices.append((version, tier, chip_rank, name, device["udid"]))
if not choices:
    sys.exit("No available iPad simulator")
print(max(choices)[-1])
')

xcodebuild -quiet -project CashManagement.xcodeproj -scheme CashManagement \
    -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

bundle=com.cashmanagement.app
app_bundle=build/Build/Products/Debug-iphonesimulator/CashManagement.app
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app_bundle"
original_size=$(xcrun simctl ui "$udid" content_size)
ipad_original_size=""
cleanup() {
    xcrun simctl ui "$udid" content_size "$original_size"
    xcrun simctl status_bar "$udid" clear
    if [[ -n "$ipad_original_size" ]]; then
        xcrun simctl ui "$ipad_udid" content_size "$ipad_original_size"
        xcrun simctl status_bar "$ipad_udid" clear
    fi
}
trap cleanup EXIT
xcrun simctl status_bar "$udid" override --time "9:41" --batteryState charged --batteryLevel 100 \
    --wifiBars 3 --cellularBars 4
mkdir -p screenshots

target_udid="$udid"
file_prefix=""

launch() {
    local result pid
    : > "$PWD/app-errors.txt"
    result=$(SIMCTL_CHILD_SYNC_SOURCES="$PWD/GoogleSheet" xcrun simctl launch --terminate-running-process --stderr="$PWD/app-errors.txt" "$target_udid" "$bundle" \
        -AppleLanguages "(vi)" -AppleLocale vi_VN -demoScreen "$1" ${2:+"$2"})
    pid=${result##* }
    # Slow machines need longer to start; a picture taken too early is blank.
    local waited=0
    until grep -q demo-ready "$PWD/app-errors.txt"; do
        if (( waited >= 60 )) || { (( waited > 5 )) && ! kill -0 "$pid" 2>/dev/null; }; then
            echo "::error::$1 never became ready ($result)" >&2
            tail -20 "$PWD/app-errors.txt" >&2 || true
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
    sleep 4
    if [[ ! "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid"; then
        echo "::error::App failed to stay running on $1 ($result)" >&2
        # A failed check names itself on standard error.
        tail -20 "$PWD/app-errors.txt" >&2 || true
        return 1
    fi
}

number=0
failed=0
capture() {
    local screen=$1 appearance=$2 end=${3:-} file
    number=$((number + 1))
    printf -v file 'screenshots/%02d-%s%s-%s.png' "$number" "$file_prefix" "$screen${end:+End}" "$appearance"
    echo "Capturing $file"
    # Keep going, so one run shows every broken screen.
    if ! launch "$screen" "$end"; then
        failed=1
        return 0
    fi
    xcrun simctl io "$target_udid" screenshot "$file"
    if (( $(stat -f %z "$file") < 95000 )); then
        sleep 5
        xcrun simctl io "$target_udid" screenshot "$file"
        if (( $(stat -f %z "$file") < 95000 )); then
            echo "::error::$screen stayed blank" >&2
            failed=1
        fi
    fi
}

xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size large
launch list || exit 1
launch migrate || failed=1
launch syncCheck || failed=1
for screen in budgets budgetForm netWorth recurring recurringForm waiting categoryRule categoryRules missingNotice move categoryFilter wallet entry walletEmpty manyAssets cardOpen cardOpenGold goldEntry coinEntry goldHistory goldRing list detail review duplicate empty guide migrate report reportQuarter reportYear sheetOff sheetOn quickEntry quickCalc quickReview entrySaved detailManual reportCategory goldTrades goldTradeForm creditDebts creditLent creditForm creditDetail creditPay installment creditEmpty settings backup backupRestore lock walletHidden transactionsHidden creditHidden; do capture "$screen" light; done
for screen in walletEmpty manyAssets list detail report goldTrades creditDetail; do capture "$screen" light -demoEnd; done
xcrun simctl ui "$udid" appearance dark
for screen in budgets netWorth waiting missingNotice move wallet entry walletEmpty cardOpen goldEntry goldHistory list detail report sheetOn quickEntry quickCalc reportCategory goldTrades creditDebts creditDetail installment settings lock walletHidden; do capture "$screen" dark; done
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size accessibility-large
for screen in budgets netWorth waiting recurringForm missingNotice move wallet entry cardOpen goldHistory list detail report quickEntry quickCalc goldTradeForm creditDebts creditForm installment settings backup; do capture "$screen" light-accessibility-large; done

# iPad captures reuse the same simulator app bundle; simctl has no simple orientation toggle for landscape.
xcrun simctl bootstatus "$ipad_udid" -b
xcrun simctl install "$ipad_udid" "$app_bundle"
ipad_original_size=$(xcrun simctl ui "$ipad_udid" content_size)
xcrun simctl status_bar "$ipad_udid" override --time "9:41" --batteryState charged --batteryLevel 100 \
    --wifiBars 3
target_udid="$ipad_udid"
file_prefix="ipad-"
xcrun simctl ui "$ipad_udid" appearance light
xcrun simctl ui "$ipad_udid" content_size large
launch list || failed=1
for screen in wallet cardOpen list detail report creditDebts quickEntry settings; do capture "$screen" light; done
xcrun simctl ui "$ipad_udid" appearance dark
for screen in wallet list; do capture "$screen" dark; done
exit "$failed"
