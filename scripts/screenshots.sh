#!/usr/bin/env bash
set -euo pipefail

# Each part builds the app and uses one simulator, so CI can run them side by side.
part=${1:?checks, light, variants or ipad}

udid=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys

pattern = r"iPad (Pro|Air) 11-inch \(M(\d+)\)" if sys.argv[1] == "ipad" else r"(iPhone) (\d+) Pro Max"
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    # Device-specific runtimes add a suffix after the version numbers.
    parsed = re.search(r"\.iOS-(\d+(?:-\d+)*)(?:-|$)", runtime)
    if not parsed:
        continue
    version = tuple(map(int, parsed[1].split("-")))
    for device in devices:
        match = re.fullmatch(pattern, device["name"])
        if match:
            model = int(match[2])
            choices.append((model == 18, model, version, match[1], device["udid"]))
if not choices:
    sys.exit("No available simulator")
print(max(choices)[-1])
' "$part")

xcodebuild -quiet -project CashManagement.xcodeproj -scheme CashManagement \
    -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

bundle=com.cashmanagement.app
app_bundle=build/Build/Products/Debug-iphonesimulator/CashManagement.app
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app_bundle"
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
    : > "$PWD/app-errors.txt"
    result=$(SIMCTL_CHILD_SYNC_SOURCES="$PWD/GoogleSheet" xcrun simctl launch --terminate-running-process --stderr="$PWD/app-errors.txt" "$udid" "$bundle" \
        -AppleLanguages "(vi)" -AppleLocale vi_VN -demoScreen "$1" ${2:+"$2"})
    pid=${result##* }
    # Slow machines need longer to start; a picture taken too early is blank.
    local waited=0
    until grep -q demo-ready "$PWD/app-errors.txt"; do
        if (( waited >= ${3:-60} )) || { (( waited > 5 )) && ! kill -0 "$pid" 2>/dev/null; }; then
            echo "::error::$1 never became ready ($result)" >&2
            tail -120 "$PWD/app-errors.txt" >&2 || true
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
    sleep 4
    if [[ ! "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid"; then
        echo "::error::App failed to stay running on $1 ($result)" >&2
        # A failed check names itself on standard error.
        tail -120 "$PWD/app-errors.txt" >&2 || true
        return 1
    fi
}

number=0
failed=0
capture() {
    local screen=$1 appearance=$2 end=${3:-} file
    number=$((number + 1))
    printf -v file 'screenshots/%02d-%s%s-%s.png' "$number" "$prefix" "$screen${end:+End}" "$appearance"
    echo "Capturing $file"
    # Keep going, so one run shows every broken screen.
    if ! launch "$screen" "$end"; then
        failed=1
        return 0
    fi
    xcrun simctl io "$udid" screenshot "$file"
    if (( $(stat -f %z "$file") < 95000 )); then
        sleep 5
        xcrun simctl io "$udid" screenshot "$file"
        if (( $(stat -f %z "$file") < 95000 )); then
            echo "::error::$screen stayed blank" >&2
            failed=1
        fi
    fi
}

xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size large
prefix=""
launch list || exit 1
case "$part" in
checks)
    launch migrate || failed=1
    launch screenCheck || failed=1
    launch syncCheck "" 240 || failed=1
    grep "syncCheck 5000" "$PWD/app-errors.txt" || true
    ;;
light)
    for screen in budgets budgetForm netWorth recurring recurringForm waiting categoryRule categoryRules missingNotice move categoryFilter wallet entry walletEmpty manyAssets cardOpen cardOpenGold goldEntry coinEntry goldHistory goldRing list detail review duplicate empty guide migrate report reportDay reportPast walletRing reportQuarter reportYear sheetOff sheetOn widget widgetBill widgetIncome quickEntry quickCalc quickReview entrySaved detailManual reportCategory goldTrades goldTradeForm creditDebts creditLent creditForm creditDetail creditPay installment creditEmpty settings backup backupRestore syncOff syncOn syncJoin syncAgain syncFailed syncUpdate syncDamaged syncTakeOver syncProgress lock walletHidden transactionsHidden creditHidden; do capture "$screen" light; done
    for screen in chartGold chartCoin chartFund chartNoCapital chartBank capitalForm amountMoved; do capture "$screen" light; done
    for screen in screenA screenB screenUnknown screenCard screenNotices balancePage balancePick balanceCard; do capture "$screen" light; done
    for screen in walletEmpty manyAssets list detail report goldTrades creditDetail; do capture "$screen" light -demoEnd; done
    ;;
variants)
    xcrun simctl ui "$udid" appearance dark
    for screen in budgets netWorth waiting missingNotice move wallet entry walletEmpty cardOpen goldEntry goldHistory list detail report reportDay walletRing sheetOn widget widgetBill widgetIncome quickEntry quickCalc reportCategory goldTrades creditDebts creditDetail installment settings syncOn syncJoin lock walletHidden screenA screenNotices balancePage balancePick; do capture "$screen" dark; done
    for screen in chartGold chartFund chartNoCapital capitalForm amountMoved; do capture "$screen" dark; done
    xcrun simctl ui "$udid" appearance light
    xcrun simctl ui "$udid" content_size accessibility-large
    for screen in budgets netWorth waiting recurringForm missingNotice move wallet entry cardOpen goldHistory list detail report reportDay walletRing widget quickEntry quickCalc goldTradeForm creditDebts creditForm screenA screenNotices balancePage balancePick installment settings backup syncOn syncJoin; do capture "$screen" light-accessibility-large; done
    for screen in chartGold chartFund chartNoCapital capitalForm amountMoved; do capture "$screen" light-accessibility-large; done
    ;;
ipad)
    prefix="ipad-"
    for screen in wallet cardOpen chartGold list detail report creditDebts quickEntry settings syncOn syncJoin; do capture "$screen" light; done
    xcrun simctl ui "$udid" appearance dark
    for screen in wallet list; do capture "$screen" dark; done
    ;;
*) echo "Unknown part $part" >&2; exit 1 ;;
esac
exit "$failed"
