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

xcodebuild -quiet -project CashManagement.xcodeproj -scheme CashManagement \
    -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

bundle=com.cashmanagement.app
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" build/Build/Products/Debug-iphonesimulator/CashManagement.app
original_size=$(xcrun simctl ui "$udid" content_size)
cleanup() {
    xcrun simctl ui "$udid" content_size "$original_size"
    xcrun simctl status_bar "$udid" clear
}
trap cleanup EXIT
xcrun simctl status_bar "$udid" override --time "9:41" --batteryState charged --batteryLevel 100 \
    --wifiBars 3 --cellularBars 4
mkdir -p screenshots

launch() {
    local result pid
    result=$(xcrun simctl launch --terminate-running-process "$udid" "$bundle" \
        -AppleLanguages "(vi)" -AppleLocale vi_VN -demoScreen "$1")
    pid=${result##* }
    sleep "$2"
    if [[ ! "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid"; then
        echo "::error::App failed to stay running on $1 ($result)" >&2
        # The failed check names itself in the app's own log.
        xcrun simctl spawn "$udid" log show --last 2m --style compact \
            --predicate 'process == "CashManagement" AND messageType == 17' | grep -v CoreData | tail -20 >&2 || true
        report=$(ls -t "$HOME"/Library/Logs/DiagnosticReports/CashManagement*.ips 2>/dev/null | head -1 || true)
        [[ -z "$report" ]] || grep -A6 '"asi"' "$report" >&2 || true
        return 1
    fi
}

number=0
failed=0
capture() {
    local screen=$1 appearance=$2 file
    number=$((number + 1))
    printf -v file 'screenshots/%02d-%s-%s.png' "$number" "$screen" "$appearance"
    echo "Capturing $file"
    # Keep going, so one run shows every broken screen.
    if ! launch "$screen" 6; then
        failed=1
        return 0
    fi
    xcrun simctl io "$udid" screenshot "$file"
}

xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size large
launch list 10 || exit 1
launch migrate 8 || failed=1
for screen in wallet entry walletEmpty manyAssets cardOpen cardOpenGold goldEntry coinEntry goldHistory goldRing list detail review duplicate empty guide migrate report reportQuarter reportYear sheetOff sheetOn quickEntry quickCalc quickReview entrySaved detailManual reportCategory goldTrades goldTradeForm creditDebts creditLent creditForm creditDetail creditPay installment creditEmpty settings backup backupRestore lock walletHidden transactionsHidden creditHidden; do capture "$screen" light; done
xcrun simctl ui "$udid" appearance dark
for screen in wallet entry walletEmpty cardOpen goldEntry goldHistory list detail report sheetOn quickEntry quickCalc reportCategory goldTrades creditDebts creditDetail installment settings lock walletHidden; do capture "$screen" dark; done
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size accessibility-large
for screen in wallet entry cardOpen goldHistory list detail report quickEntry quickCalc goldTradeForm creditDebts creditForm installment settings backup; do capture "$screen" light-accessibility-large; done
exit "$failed"
