load test_helper

setup() {
  common_setup
  printf '[web]\ngood1\ngood2\n[db]\ndown1\n[extra]\ngood1\n' >"$TEST_TMP/inv.ini"
  export ICECTL_INVENTORY="$TEST_TMP/inv.ini" ICECTL_FLEET_RESULTS_DIR="$TEST_TMP/results"
  make_stub ssh 'while [ "$1" != "--" ]; do shift; done; shift
host=$1
echo "$host" >> "$STUB_CALLS"
case $host in
  down*) echo "no route" >&2; exit 255 ;;
  bad*) exit 3 ;;
esac
echo "ran on $host: $2"'
}
teardown() { common_teardown; }

@test "fleet_status_for maps exit codes" {
  srun fleet 'fleet_status_for 0; fleet_status_for 124; fleet_status_for 255; fleet_status_for 3'
  [ "$output" = $'OK\nTIMEOUT\nUNREACHABLE\nFAILED' ]
}

@test "fleet_hosts selects one group" {
  srun fleet 'fleet_hosts "$ICECTL_INVENTORY" db'
  [ "$output" = "down1" ]
}

@test "valid_host rejects option-like names" {
  srun fleet 'valid_host -oProxyCommand=x'
  [ "$status" -ne 0 ]
}

@test "all hosts OK gives exit 0 and captures output" {
  run "$ICECTL" fleet run -g web -c hostname
  [ "$status" -eq 0 ]
  [[ "$output" == *"good1"*"OK"* ]]
  grep -q 'ran on good1: hostname' "$TEST_TMP"/results/*/good1.out
}

@test "an unreachable host is reported and gives exit 1" {
  run "$ICECTL" fleet run -g all -c hostname
  [ "$status" -eq 1 ]
  [[ "$output" == *"down1"*"UNREACHABLE"*"255"* ]]
}

@test "a host in two groups runs once" {
  run "$ICECTL" fleet run -g all -c hostname
  [ "$(grep -c '^good1$' "$STUB_CALLS")" -eq 1 ]
}

@test "dry-run makes no ssh calls" {
  run "$ICECTL" --dry-run fleet run -g web -c hostname
  [ "$status" -eq 0 ]
  [ "$(grep -c 'DRY-RUN' <<<"$output")" -eq 2 ]
  [ ! -e "$STUB_CALLS" ]
}

@test "invalid host name in the inventory is refused before any ssh" {
  printf '[web]\n-oProxyCommand=evil\n' >"$TEST_TMP/bad.ini"
  run "$ICECTL" fleet run -g web -c hostname -i "$TEST_TMP/bad.ini"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid host name"* ]]
  [ ! -e "$STUB_CALLS" ]
}

@test "usage errors exit 2" {
  run "$ICECTL" fleet run -c x
  [ "$status" -eq 2 ]
  run "$ICECTL" fleet run -g web
  [ "$status" -eq 2 ]
  run "$ICECTL" fleet run -g web -c x -s /dev/null
  [ "$status" -eq 2 ]
  run "$ICECTL" fleet run -g web -c x -p 0
  [ "$status" -eq 2 ]
}

@test "unknown group exits 1" {
  run "$ICECTL" fleet run -g nope -c x
  [ "$status" -eq 1 ]
}
