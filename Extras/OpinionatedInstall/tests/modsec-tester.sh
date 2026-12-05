#!/usr/bin/env bash
#
# modsec-tester.sh: send realistic TradingView-style alerts through Apache to Relay,
# so ModSecurity's rule hits can be reviewed before SecRuleEngine is switched On.
#
# Every payload uses the FAKE Identity "test-not-real". Relay refuses each one at
# its identity check, before it contacts any broker. Never put a real Identity here.
#
# Each test is sent with its own Host header (<name>.relay.test), so ModSecurity's
# log lines show which payload tripped which rule. Read them as root with:
#   grep ModSecurity /var/log/apache2/relay-error.log | grep -oE '\[(id|msg|hostname) "[^"]*"\]'
#
# Usage: ./modsec-tester.sh [URL]       default URL http://127.0.0.1:8080/

set -uo pipefail
URL="${1:-http://127.0.0.1:8080/}"
ID="test-not-real"
# One of TradingView's webhook addresses, as cloudflared would pass it on
TV_IP="52.89.214.238"

declare -a NAMES BODIES
add() { NAMES+=("$1"); BODIES+=("$2"); }

add market-buy   '{"Exchange":"oanda","Account":"MAIN","Action":"Buy","Asset":"EURUSD","Units":"1","Identity":"'"$ID"'"}'
add market-sell  '{"Exchange":"oanda","Account":"MAIN","Action":"Sell","Asset":"EURUSD","Units":"-1","Identity":"'"$ID"'"}'
add close        '{"Exchange":"oanda","Account":"MAIN","Action":"Close","Asset":"EURUSD","Identity":"'"$ID"'"}'
add limit        '{"Exchange":"oanda","Account":"MAIN","Action":"Buy","Asset":"EURUSD","Units":"1","OrderType":"Limit","Price":"1.08250","Identity":"'"$ID"'"}'
add percent      '{"Exchange":"oanda","Account":"MAIN","Action":"Buy","Asset":"EURUSD","USD":"5%","Identity":"'"$ID"'"}'
add remap        '{"Exchange":"oanda","Account":"MAIN","Action":"Buy","Asset":"EUR/USD","Units":"1","RemapSymbol":"Yes","Identity":"'"$ID"'"}'
add conditional  '{"Action":"Buy","Exchange":"oanda","Account":"MAIN","Asset":"EURUSD","EnforceFIFO":"Yes","Units":"-1","RemapSymbol":"Yes","Link":"https://www.tradingview.com/chart/M4dbBVTB/","Comment":"Conditional order entries","Conditional":"Yes","ConditionalOneShot":"Yes","Direction":"Short","SellAction":"Sell","TakeProfit":"5p","StopLoss":"200p","Identity":"'"$ID"'"}'
add ledgernotes  '{"Exchange":"oanda","Account":"MAIN","Action":"Buy","Asset":"EURUSD","Units":"1","LedgerNotes":"RSI(14) < 30 & MACD cross up; entry 1.0825, don'"'"'t add","Identity":"'"$ID"'"}'
add multi-dsr    '{"Exchange":"dsr,oanda","Account":"Sandbox,MAIN","Action":"Buy","Asset":"EURUSD","Units":"1","Identity":"'"$ID"'"}'

pass=0
for i in "${!NAMES[@]}"; do
  n="${NAMES[$i]}"; b="${BODIES[$i]}"
  # Body must be valid JSON, or the test proves nothing
  if ! printf '%s' "$b" | python3 -I -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
    printf '%-12s  BAD TEST: body is not valid JSON\n' "$n"; continue
  fi
  out="$(curl -sS -m 20 -X POST "$URL" \
        -H "Host: $n.relay.test" \
        -H 'Content-Type: application/json; charset=utf-8' \
        -H 'User-Agent: Go-http-client/1.1' \
        -H "CF-Connecting-IP: $TV_IP" \
        --data-binary "$b" -w '\n%{http_code}' 2>&1 | tr -d '\r')"
  code="${out##*$'\n'}"
  # Relay's first refusal: it checks the account config, then the Identity
  reply="$(printf '%s' "$out" | sed '$d' | grep -m1 -oE '(Reading Configuration|Identity verification) failed with: .*' || true)"
  printf '%-12s  HTTP %s  %s\n' "$n" "$code" "${reply:-(no refusal line from Relay: CHECK THIS)}"
  [[ "$code" == 200 && -n "$reply" ]] && pass=$((pass+1))
done
echo "--- $pass of ${#NAMES[@]} reached Relay through Apache and were refused by Relay, as expected"
