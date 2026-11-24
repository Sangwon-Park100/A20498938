#!/bin/bash
# SLI test for the Resume Builder, run against the live load balancer.
# SLI: how long one page request takes, measured from this laptop, network time included.
# SLO: 95 percent of requests finish within 120 ms, and every request returns 200.
# Building a resume is not measured here: it waits for Gemini, which takes 10 to 30 seconds.
# Usage: ./sli_test.sh [requests per page, default 50]
set -u
cd "$(dirname "$0")"
if [ ! -f stack_outputs.env ]; then
  echo "stack_outputs.env not found. Run create_app_stack.sh first."
  exit 1
fi
export $(grep -v '^#' .env | xargs)
export $(grep -v '^#' stack_outputs.env | xargs)

N="${1:-50}"
SLO_MS=120
UP="http://$ALB_DNS_NAME:$UPLOADER_LISTENER_PORT"
VW="http://$ALB_DNS_NAME:$VIEWER_LISTENER_PORT"
TIMES=$(mktemp)
MISSED=0

# measure <label> <url>: sends N requests one after another and prints the numbers
measure() {
  local ok=0 code t i avg p50 p95 max fast
  : > "$TIMES"
  for i in $(seq 1 "$N"); do
    read -r code t < <(curl -s -o /dev/null -w '%{http_code} %{time_total}\n' --max-time 5 "$2")
    if [ "$code" = "200" ]; then ok=$((ok + 1)); fi
    echo "$t" >> "$TIMES"
  done
  read -r avg p50 p95 max fast < <(sort -n "$TIMES" | awk -v slo="$SLO_MS" '
    { ms = $1 * 1000; v[NR] = ms; sum += ms; if (ms <= slo) fast++ }
    END { n = NR; printf "%.0f %.0f %.0f %.0f %.0f\n", sum / n, v[int((n * 50 + 99) / 100)],
          v[int((n * 95 + 99) / 100)], v[n], fast * 100 / n }')
  echo "$1   $2"
  echo "  $ok/$N OK   avg $avg ms   p50 $p50 ms   p95 $p95 ms   max $max ms   within $SLO_MS ms: $fast%"
  if [ "$ok" = "$N" ] && [ "$p95" -le "$SLO_MS" ]; then
    echo "  SLO met"
  else
    echo "  SLO missed"
    MISSED=1
  fi
  echo
}

echo "SLI test: $N requests per page from this laptop"
echo "SLO: 95% of requests within $SLO_MS ms, and every request returns 200"
echo

measure "Uploader page" "$UP/"
ID=$(cat /tmp/fp-last-resume-id 2>/dev/null || true)
if [[ "$ID" =~ ^[a-f0-9]{32}$ ]]; then
  measure "Resume page, read from S3" "$UP/resume/$ID"
else
  echo "No resume id yet, so the viewer home page is measured instead. Run ./integration_test.sh first."
  echo
  measure "Viewer page" "$VW/"
fi

rm -f "$TIMES"
if [ "$MISSED" = "0" ]; then
  echo "Result: SLO met for every page."
else
  echo "Result: SLO missed. Run it once more, because Wi-Fi can add delay."
fi
exit "$MISSED"
