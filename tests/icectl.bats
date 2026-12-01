load test_helper
setup() { common_setup; }
teardown() { common_teardown; }

@test "version subcommand prints the VERSION file" {
  run "$ICECTL" version
  [ "$status" -eq 0 ]
  [ "$output" = "icectl $(cat "$ICECTL_ROOT/VERSION")" ]
}

@test "--version flag works" {
  run "$ICECTL" --version
  [ "$status" -eq 0 ]
  [[ "$output" == icectl\ * ]]
}

@test "no arguments prints help and exits 0" {
  run "$ICECTL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"USAGE:"* ]]
}

@test "unknown command exits 2" {
  run "$ICECTL" bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"Unknown command: bogus"* ]]
}

@test "unknown global option exits 2" {
  run "$ICECTL" --nope version
  [ "$status" -eq 2 ]
}

@test "--log-level without a value exits 2" {
  run "$ICECTL" --log-level
  [ "$status" -eq 2 ]
}

@test "every subcommand has --help" {
  local c
  for c in users logs deploy fleet gh health; do
    run "$ICECTL" "$c" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"USAGE:"* ]]
  done
}

@test "'help COMMAND' shows that command's help" {
  run "$ICECTL" help deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"icectl deploy"* ]]
}

@test "sourcing bin/icectl does not run main" {
  run bash -c 'source "$1/bin/icectl"; declare -F main' _ "$ICECTL_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = "main" ]
}

@test "config: built-in default log level is INFO" {
  run bash -c 'source "$1/bin/icectl"; load_config; echo "$ICECTL_LOG_LEVEL"' _ "$ICECTL_ROOT"
  [ "$output" = "INFO" ]
}

@test "config: user file overrides system file" {
  echo 'ICECTL_LOG_LEVEL=WARN' >"$TEST_TMP/sys.conf"
  echo 'ICECTL_LOG_LEVEL=ERROR' >"$TEST_TMP/user.conf"
  run env ICECTL_SYSTEM_CONF="$TEST_TMP/sys.conf" ICECTL_USER_CONF="$TEST_TMP/user.conf" \
    bash -c 'source "$1/bin/icectl"; load_config; echo "$ICECTL_LOG_LEVEL"' _ "$ICECTL_ROOT"
  [ "$output" = "ERROR" ]
}

@test "config: environment overrides config files" {
  echo 'ICECTL_LOG_LEVEL=ERROR' >"$TEST_TMP/user.conf"
  run env ICECTL_USER_CONF="$TEST_TMP/user.conf" ICECTL_LOG_LEVEL=DEBUG \
    bash -c 'source "$1/bin/icectl"; load_config; echo "$ICECTL_LOG_LEVEL"' _ "$ICECTL_ROOT"
  [ "$output" = "DEBUG" ]
}

@test "config: command-line flag overrides environment" {
  run env ICECTL_LOG_LEVEL=ERROR \
    bash -c 'source "$1/bin/icectl"; main --log-level debug --version >/dev/null; echo "$ICECTL_LOG_LEVEL"' _ "$ICECTL_ROOT"
  [ "$output" = "DEBUG" ]
}
