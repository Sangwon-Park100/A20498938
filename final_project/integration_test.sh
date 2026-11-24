#!/bin/bash
# Integration test for the Resume Builder, run against the live load balancer.
# It follows the same path a classmate uses: upload page, Gemini, S3, the viewer and the download link.
# Each run builds one resume, so it uses one Gemini call and one upload from the hourly limit.
# Usage: ./integration_test.sh
set -u
cd "$(dirname "$0")"
if [ ! -f stack_outputs.env ]; then
  echo "stack_outputs.env not found. Run create_app_stack.sh first."
  exit 1
fi
export $(grep -v '^#' .env | xargs)
export $(grep -v '^#' stack_outputs.env | xargs)

UP="http://$ALB_DNS_NAME:$UPLOADER_LISTENER_PORT"
VW="http://$ALB_DNS_NAME:$VIEWER_LISTENER_PORT"
TMP=$(mktemp -d)
PASSED=0
FAILED=0

# check <number> <what it shows> <0 if it passed> <detail shown only on failure>
check() {
  if [ "$3" = "0" ]; then
    PASSED=$((PASSED + 1))
    echo "PASS $1  $2"
  else
    FAILED=$((FAILED + 1))
    echo "FAIL $1  $2  $4"
  fi
}

echo "Integration test against $UP"
echo

CODE=$(curl -s -o "$TMP/home.html" -D "$TMP/home.hdr" -w '%{http_code}' --max-time 10 "$UP/")
[ "$CODE" = "200" ] && grep -q "Resume Builder" "$TMP/home.html" && grep -qi "form-action 'self'" "$TMP/home.hdr"
check 1 "Uploader page loads, with the CSP rule form-action 'self'" $? "(HTTP $CODE)"

CODE=$(curl -s -o "$TMP/viewer.html" -w '%{http_code}' --max-time 10 "$VW/")
[ "$CODE" = "200" ] && grep -q "Resume viewer" "$TMP/viewer.html"
check 2 "Viewer answers on port $VIEWER_LISTENER_PORT" $? "(HTTP $CODE)"

head -c 120000 /dev/zero | tr '\0' 'a' > "$TMP/big.txt"
CODE=$(curl -s -o "$TMP/big.html" -w '%{http_code}' --max-time 20 \
  -F "resume=@$TMP/big.txt;type=text/plain" -F "job=@samples/job_description.txt;type=text/plain" "$UP/generate")
[ "$CODE" = "413" ] && grep -q "100 KB or smaller" "$TMP/big.html"
check 3 "A file over 100 KB is refused before Gemini is called" $? "(HTTP $CODE)"

echo "       Building a resume from the sample files. Gemini takes 10 to 30 seconds..."
IFS='|' read -r CODE LOC SECS < <(curl -s -o "$TMP/gen.html" -w '%{http_code}|%{redirect_url}|%{time_total}\n' \
  --max-time 60 -F "resume=@samples/resume.txt;type=text/plain" -F "job=@samples/job_description.txt;type=text/plain" \
  "$UP/generate")
ID="${LOC##*/}"
MSG=$(grep -o '<div class="error">[^<]*' "$TMP/gen.html" 2>/dev/null | sed 's/.*">//')
[ "$CODE" = "303" ] && [ "${LOC%/*}" = "$UP/resume" ] && [[ "$ID" =~ ^[a-f0-9]{32}$ ]]
check 4 "Upload builds a resume and redirects to the same port, in ${SECS%.*} s" $? "(HTTP $CODE $MSG)"

if [[ "$ID" =~ ^[a-f0-9]{32}$ ]]; then
  CODE=$(curl -s -o "$TMP/resume.html" -w '%{http_code}' --max-time 10 "$UP/resume/$ID")
  [ "$CODE" = "200" ] && grep -qi "ada student" "$TMP/resume.html" && grep -q "Download .docx" "$TMP/resume.html"
  check 5 "Resume page opens through the port $UPLOADER_LISTENER_PORT rule, read from S3" $? "(HTTP $CODE)"

  CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$VW/resume/$ID")
  [ "$CODE" = "200" ]
  check 6 "The same resume opens on the viewer port $VIEWER_LISTENER_PORT" $? "(HTTP $CODE)"

  IFS='|' read -r CODE SIGNED < <(curl -s -o /dev/null -w '%{http_code}|%{redirect_url}\n' --max-time 10 \
    "$UP/resume/$ID/download")
  DL=$(curl -s -o "$TMP/resume.docx" -w '%{http_code}' --max-time 20 "$SIGNED")
  [ "$CODE" = "302" ] && [[ "$SIGNED" == *"X-Amz-Expires=300"* ]] && [ "$DL" = "200" ] \
    && [ "$(head -c 2 "$TMP/resume.docx" 2>/dev/null)" = "PK" ]
  check 7 "Download uses a signed S3 link that expires in 300 seconds, and the file is a .docx" $? "(HTTP $CODE, $DL)"

  CODE=$(curl -s -o "$TMP/email.html" -w '%{http_code}' --max-time 10 --data-urlencode "email=not-an-email" \
    "$UP/resume/$ID/email")
  [ "$CODE" = "400" ] && grep -q "Please enter a valid email address" "$TMP/email.html"
  check 8 "An invalid email address is refused before SNS is called" $? "(HTTP $CODE)"
else
  for N in 5 6 7 8; do
    FAILED=$((FAILED + 1))
    echo "SKIP $N  Needs the resume from check 4, and none was built"
  done
fi

CODE=$(curl -s -o "$TMP/missing.html" -w '%{http_code}' --max-time 10 "$UP/resume/0123456789abcdef0123456789abcdef")
[ "$CODE" = "404" ] && grep -q "does not exist or has expired" "$TMP/missing.html"
check 9 "An unknown resume id shows a not found page" $? "(HTTP $CODE)"

rm -rf "$TMP"
echo
echo "$PASSED of $((PASSED + FAILED)) checks passed."
if [[ "$ID" =~ ^[a-f0-9]{32}$ ]]; then
  echo "$ID" > /tmp/fp-last-resume-id
  echo "Resume page: $UP/resume/$ID"
fi
[ "$FAILED" = "0" ]
