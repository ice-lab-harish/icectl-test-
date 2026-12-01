load test_helper
setup() { common_setup; }
teardown() { common_teardown; }

logit() { # logit 'ENV=1 ...' 'shell code'
  run env $1 bash -c 'source "$1/lib/log.sh"; eval "$2"' _ "$ICECTL_ROOT" "$2"
}

@test "INFO is shown by default with level tag" {
  logit "X=1" 'log_info hello'
  [ "$status" -eq 0 ]
  [[ "$output" == *"[INFO ] hello"* ]]
}

@test "timestamp has YYYY-MM-DD HH:MM:SS format" {
  logit "X=1" 'log_info hello'
  [[ "$output" =~ ^\[[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}\] ]]
}

@test "DEBUG is hidden by default" {
  logit "X=1" 'log_debug secret'
  [ -z "$output" ]
}

@test "DEBUG shows with ICECTL_DEBUG=1" {
  logit "ICECTL_DEBUG=1" 'log_debug visible'
  [[ "$output" == *"[DEBUG] visible"* ]]
}

@test "quiet hides INFO but keeps WARN" {
  logit "ICECTL_QUIET=1" 'log_info a; log_warn b'
  [[ "$output" != *"a"*"[INFO"* ]]
  [[ "$output" == *"[WARN ] b"* ]]
  [[ "$output" != *"[INFO ]"* ]]
}

@test "quiet wins over debug" {
  logit "ICECTL_QUIET=1 ICECTL_DEBUG=1" 'log_debug d; log_info i'
  [ -z "$output" ]
}

@test "log level ERROR hides WARN" {
  logit "ICECTL_LOG_LEVEL=ERROR" 'log_warn w; log_error e'
  [[ "$output" != *"[WARN"* ]]
  [[ "$output" == *"[ERROR] e"* ]]
}

@test "logs go to stderr, not stdout" {
  run --separate-stderr bash -c 'source "$1/lib/log.sh"; log_info hi' _ "$ICECTL_ROOT"
  [ -z "$output" ]
  [[ "$stderr" == *"hi"* ]]
}

@test "no colour codes when output is not a terminal" {
  logit "X=1" 'log_error boom'
  [[ "$output" != *$'\033'* ]]
}
