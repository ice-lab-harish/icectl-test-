load test_helper

setup() {
  common_setup
  printf '/bin/bash\n/bin/sh\n' >"$TEST_TMP/shells"
  export ICECTL_SHELLS_FILE="$TEST_TMP/shells"
  # Pretend no user exists; make any real account change record itself.
  make_stub id 'exit 1'
  make_stub getent 'exit 2'
  local c
  for c in useradd groupadd userdel usermod chpasswd chage; do
    make_stub "$c" "echo $c >> \"\$STUB_CALLS\""
  done
  printf 'username,full_name,team,shell,action\namit.shah,Amit Shah,devs,/bin/bash,create\nneha.rao,Neha Rao,qa,/bin/bash,create\n' >"$TEST_TMP/good.csv"
  printf 'username,full_name,team,shell,action\namit.shah,Amit Shah,devs,/bin/bash,create\nravi k,Ravi Kumar,qa,/bin/bash,create\nxy,Short Name,ops,/bin/bash,create\ninvalid.team,Bad Team,finance,/bin/bash,create\n' >"$TEST_TMP/bad.csv"
}
teardown() { common_teardown; }

@test "validate_user_row accepts a good row" {
  srun users 'validate_user_row amit.shah devs /bin/bash create'
  [ "$status" -eq 0 ]
}

@test "validate_user_row rejects a username with a space" {
  srun users 'validate_user_row "ravi k" qa /bin/bash create'
  [ "$status" -eq 1 ]
  [ "$output" = "Username: ravi k" ]
}

@test "validate_user_row rejects a username with a dollar sign" {
  srun users 'validate_user_row "bad\$name" qa /bin/bash create'
  [ "$status" -eq 1 ]
}

@test "validate_user_row rejects a too-short username" {
  srun users 'validate_user_row xy ops /bin/bash create'
  [ "$status" -eq 1 ]
}

@test "validate_user_row rejects an unknown team" {
  srun users 'validate_user_row amit.shah finance /bin/bash create'
  [ "$status" -eq 1 ]
  [ "$output" = "Team: finance" ]
}

@test "validate_user_row rejects a shell not in the shells file" {
  srun users 'validate_user_row amit.shah devs /bin/zsh create'
  [ "$status" -eq 1 ]
  [ "$output" = "Shell: /bin/zsh" ]
}

@test "validate_user_row rejects an unknown action" {
  srun users 'validate_user_row amit.shah devs /bin/bash delete'
  [ "$status" -eq 1 ]
  [ "$output" = "Action: delete" ]
}

@test "onboard without -f exits 2" {
  run "$ICECTL" users onboard
  [ "$status" -eq 2 ]
}

@test "onboard with a missing file exits 1" {
  run "$ICECTL" users onboard -f "$TEST_TMP/nope.csv" -n
  [ "$status" -eq 1 ]
}

@test "onboard with an unknown option exits 2" {
  run "$ICECTL" users onboard -z
  [ "$status" -eq 2 ]
}

@test "onboard real run as non-root is refused" {
  [ "$EUID" -ne 0 ] || skip "running as root"
  run "$ICECTL" users onboard -f "$TEST_TMP/good.csv"
  [ "$status" -eq 1 ]
  [[ "$output" == *"must be run as root"* ]]
}

@test "dry-run (-n) reports actions and changes nothing" {
  run "$ICECTL" users onboard -f "$TEST_TMP/good.csv" -n
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Would create user' <<<"$output")" -eq 2 ]
  [ ! -e "$STUB_CALLS" ]
}

@test "global --dry-run also changes nothing" {
  run "$ICECTL" --dry-run users onboard -f "$TEST_TMP/good.csv"
  [ "$status" -eq 0 ]
  [ ! -e "$STUB_CALLS" ]
}

@test "invalid rows are counted and give exit 1" {
  run "$ICECTL" users onboard -f "$TEST_TMP/bad.csv" -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"INVALID: Username: ravi k"* ]]
  [[ "$output" == *"created=0 removed=0 skipped=0 invalid=3"* ]]
}
