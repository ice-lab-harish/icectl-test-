load test_helper
setup() { common_setup; health_sandbox 500; }
teardown() { common_teardown; }

@test "status thresholds are inclusive: 79 OK, 80 WARN, 90 CRIT" {
  srun health 'health_status_for 79 80 90'
  [ "$output" = "OK" ]
  srun health 'health_status_for 80 80 90'
  [ "$output" = "WARN" ]
  srun health 'health_status_for 89 80 90'
  [ "$output" = "WARN" ]
  srun health 'health_status_for 90 80 90'
  [ "$output" = "CRIT" ]
}

@test "threshold validation rejects bad values" {
  srun health 'health_valid_thresholds 80 90'
  [ "$status" -eq 0 ]
  srun health 'health_valid_thresholds 95 90'
  [ "$status" -ne 0 ]
  srun health 'health_valid_thresholds abc 90'
  [ "$status" -ne 0 ]
  srun health 'health_valid_thresholds 0 90'
  [ "$status" -ne 0 ]
}

@test "exit code mapping: crit 2, warn 1, ok 0" {
  srun health 'HEALTH_WARN=1; HEALTH_CRIT=1; health_exit_code'
  [ "$output" = "2" ]
  srun health 'HEALTH_WARN=1; HEALTH_CRIT=0; health_exit_code'
  [ "$output" = "1" ]
  srun health 'HEALTH_WARN=0; HEALTH_CRIT=0; health_exit_code'
  [ "$output" = "0" ]
}

@test "healthy host exits 0 with JSON summary" {
  run --separate-stderr "$ICECTL" health --skip-updates --json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.summary.crit == 0 and .summary.warn == 0 and (.checks | length) == 10'
}

@test "table output ends with a summary line" {
  run --separate-stderr "$ICECTL" health --skip-updates
  [ "$status" -eq 0 ]
  [[ "$output" == *"Summary: OK=10 WARN=0 CRIT=0"* ]]
}

@test "85% memory use gives a warning and exit 1" {
  health_sandbox 150
  run --separate-stderr "$ICECTL" health --skip-updates
  [ "$status" -eq 1 ]
  [[ "$output" == *"WARN"*"Memory"* ]]
}

@test "95% memory use is critical and exits 2" {
  health_sandbox 50
  run --separate-stderr "$ICECTL" health --skip-updates
  [ "$status" -eq 2 ]
}

@test "a stopped service is critical" {
  make_stub systemctl 'echo inactive'
  run --separate-stderr "$ICECTL" health --skip-updates
  [ "$status" -eq 2 ]
  [[ "$output" == *"CRIT"*"Service nginx"* ]]
}

@test "usage errors exit 64" {
  run "$ICECTL" health -w 95 -c 90
  [ "$status" -eq 64 ]
  run "$ICECTL" health --bogus
  [ "$status" -eq 64 ]
}

@test "--report writes an HTML file" {
  run "$ICECTL" health --skip-updates --report "$TEST_TMP/r.html"
  [ "$status" -eq 0 ]
  grep -q '<table>' "$TEST_TMP/r.html"
}

@test "dry-run does not write the report" {
  run "$ICECTL" --dry-run health --skip-updates --report "$TEST_TMP/r.html"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_TMP/r.html" ]
}
