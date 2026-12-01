load test_helper
setup() { common_setup; deploy_sandbox; }
teardown() { common_teardown; }

@test "usage errors exit 64" {
  run "$ICECTL" deploy
  [ "$status" -eq 64 ]
  run "$ICECTL" deploy 1.x
  [ "$status" -eq 64 ]
  run "$ICECTL" deploy --bogus
  [ "$status" -eq 64 ]
}

@test "--list marks the active release" {
  run "$ICECTL" deploy --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"[ACTIVE] v1.2-20260101000000"* ]]
}

@test "dry-run changes nothing" {
  run "$ICECTL" --dry-run deploy 1.3
  [ "$status" -eq 0 ]
  [[ "$output" == *"DRY-RUN: Would extract"* ]]
  [ "$(readlink "$APP/current")" = "$APP/releases/v1.2-20260101000000" ]
  [ "$(ls "$APP/releases" | wc -l)" -eq 1 ]
  [ ! -e "$STUB_CALLS" ]
}

@test "successful deploy switches the symlink and restarts the service" {
  run "$ICECTL" deploy 1.3
  [ "$status" -eq 0 ]
  [[ "$(readlink "$APP/current")" == *"/v1.3-"* ]]
  grep -q 'systemctl restart acme-app' "$STUB_CALLS"
}

@test "unhealthy release is rolled back with exit 2" {
  run "$ICECTL" deploy 1.4
  [ "$status" -eq 2 ]
  [[ "$output" == *"ROLLED BACK"* ]]
  [ "$(readlink "$APP/current")" = "$APP/releases/v1.2-20260101000000" ]
}

@test "failed rollback exits 3 and records an alert" {
  STUB_MODE=down run "$ICECTL" deploy 1.3
  [ "$status" -eq 3 ]
  grep -q 'rollback failed' "$ICECTL_ALERT_LOG"
}

@test "checksum mismatch exits 1 and changes nothing" {
  echo tampered >>"$ART/acme-1.3.tar.gz"
  run "$ICECTL" deploy 1.3
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum verification failed"* ]]
  [ "$(readlink "$APP/current")" = "$APP/releases/v1.2-20260101000000" ]
}

@test "missing artifact exits 1" {
  run "$ICECTL" deploy 9.9
  [ "$status" -eq 1 ]
  [[ "$output" == *"Artifact not found"* ]]
}

@test "manual rollback needs an older release" {
  run "$ICECTL" deploy --rollback
  [ "$status" -eq 1 ]
  [[ "$output" == *"No suitable previous release"* ]]
}

@test "release_version strips the v and timestamp" {
  srun deploy 'release_version /x/releases/v1.2-20261126191031'
  [ "$output" = "1.2" ]
}
