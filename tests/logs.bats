load test_helper

mk_line() { # ip-suffix date hour path status
  printf '198.51.100.%s - - [%s:%s:00:00 +0530] "GET %s HTTP/1.1" %s 100 "-" "UA"\n' "$1" "$2" "$3" "$4" "$5"
}

setup() {
  common_setup
  LOG="$TEST_TMP/access.log"
  {
    local i
    for i in 1 2 3 4 5 6 7 8; do mk_line "$i" 20/Oct/2026 09 /a 200; done
    mk_line 9 20/Oct/2026 10 /b 404
    mk_line 10 20/Oct/2026 10 /c 500
    mk_line 11 19/Oct/2026 10 /c 500 # different day: must be ignored
  } >"$LOG"
}
teardown() { common_teardown; }

@test "calc_rate computes a percentage" {
  srun logs 'calc_rate 1 10'
  [ "$output" = "10.00" ]
}

@test "calc_rate with zero total is 0.00" {
  srun logs 'calc_rate 0 0'
  [ "$output" = "0.00" ]
}

@test "threshold: equal rate does not exceed" {
  srun logs 'exceeds_threshold 5.00 5'
  [ "$status" -eq 1 ]
}

@test "threshold: just above exceeds" {
  srun logs 'exceeds_threshold 5.01 5'
  [ "$status" -eq 0 ]
}

@test "valid_date rejects an impossible date" {
  srun logs 'valid_date 2026-02-30'
  [ "$status" -ne 0 ]
}

@test "valid_date accepts a real date" {
  srun logs 'valid_date 2026-10-20'
  [ "$status" -eq 0 ]
}

@test "valid_threshold enforces 0-100 and numbers only" {
  srun logs 'valid_threshold 100'
  [ "$status" -eq 0 ]
  srun logs 'valid_threshold 101'
  [ "$status" -ne 0 ]
  srun logs 'valid_threshold abc'
  [ "$status" -ne 0 ]
}

@test "json output is valid and correct" {
  run --separate-stderr "$ICECTL" logs analyze -f "$LOG" -d 2026-10-20 -o json -t 50
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.total_requests == 10 and .server_errors == 1 and .error_requests == 2 and .busiest_hour == "09"'
}

@test "json for a day with no traffic is valid with empty maps" {
  run --separate-stderr "$ICECTL" logs analyze -f "$LOG" -d 2000-01-01 -o json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.total_requests == 0 and .status_codes == {}'
}

@test "text output has the summary heading" {
  run --separate-stderr "$ICECTL" logs analyze -f "$LOG" -d 2026-10-20 -t 50
  [ "$status" -eq 0 ]
  [[ "$output" == *"===== TRAFFIC SUMMARY ====="* ]]
  [[ "$output" == *"5xx error rate: 10.00%"* ]]
}

@test "alert is sent when 5xx rate exceeds the threshold" {
  export WEBHOOK_URL=http://hook.test/x
  make_stub curl 'echo "curl $*" >> "$STUB_CALLS"; exit 0'
  run "$ICECTL" logs analyze -f "$LOG" -d 2026-10-20 -t 5
  [ "$status" -eq 0 ]
  grep -q 'hook.test' "$STUB_CALLS"
}

@test "no alert when the rate equals the threshold" {
  export WEBHOOK_URL=http://hook.test/x
  make_stub curl 'echo called >> "$STUB_CALLS"'
  run "$ICECTL" logs analyze -f "$LOG" -d 2026-10-20 -t 10
  [ "$status" -eq 0 ]
  [ ! -e "$STUB_CALLS" ]
}

@test "failed alert delivery retries 3 times and exits 3" {
  export WEBHOOK_URL=http://hook.test/x
  make_stub curl 'echo called >> "$STUB_CALLS"; exit 22'
  run "$ICECTL" logs analyze -f "$LOG" -d 2026-10-20 -t 5
  [ "$status" -eq 3 ]
  [ "$(wc -l <"$STUB_CALLS")" -eq 3 ]
  grep -q 'attempt 3/3' "$ICECTL_ALERT_LOG"
}

@test "missing webhook is logged to the alert log and exits 3" {
  run "$ICECTL" logs analyze -f "$LOG" -d 2026-10-20 -t 5
  [ "$status" -eq 3 ]
  grep -q 'WEBHOOK_URL is not configured' "$ICECTL_ALERT_LOG"
}

@test "dry-run sends no alert" {
  export WEBHOOK_URL=http://hook.test/x
  make_stub curl 'echo called >> "$STUB_CALLS"'
  run "$ICECTL" --dry-run logs analyze -f "$LOG" -d 2026-10-20 -t 5
  [ "$status" -eq 0 ]
  [[ "$output" == *"DRY-RUN: Would send alert"* ]]
  [ ! -e "$STUB_CALLS" ]
}

@test "usage errors exit 2" {
  run "$ICECTL" logs analyze
  [ "$status" -eq 2 ]
  run "$ICECTL" logs analyze -f "$LOG" -d 2026-13-45
  [ "$status" -eq 2 ]
  run "$ICECTL" logs analyze -f "$LOG" -o xml
  [ "$status" -eq 2 ]
  run "$ICECTL" logs analyze -f "$TEST_TMP/missing.log"
  [ "$status" -eq 2 ]
}
