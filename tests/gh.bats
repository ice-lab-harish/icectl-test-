load test_helper

setup() {
  common_setup
  OUT="$TEST_TMP/out"
  mkdir -p "$OUT"
  export GITHUB_TOKEN=s3cr3t-token
  export ICECTL_NOW_EPOCH
  ICECTL_NOW_EPOCH="$(date -u -d 2026-12-01 +%s)"
  cat >"$STUB_DIR/curl" <<'STUB'
#!/bin/sh
out=""; hdr=""; url=""
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2; shift 2 ;;
    -D) hdr=$2; shift 2 ;;
    -w|-H|--max-time) shift 2 ;;
    http*) url=$1; shift ;;
    *) shift ;;
  esac
done
[ -n "$hdr" ] && : > "$hdr"
code=200
case "$url" in
  */users/acme) body='{"type":"Organization"}'; [ -n "$STUB_FAIL" ] && { code=500; body='{}'; } ;;
  */user) body='{"login":"someone"}' ;;
  */orgs/acme/repos*) body='[{"name":"repoA","default_branch":"main","visibility":"public","pushed_at":"2026-11-30T00:00:00Z","owner":{"login":"acme"}},{"name":"repoB","default_branch":"main","visibility":"private","pushed_at":"2026-01-01T00:00:00Z","owner":{"login":"acme"}}]' ;;
  */branches/main/protection*) body='{"message":"Not Found"}'; code=404 ;;
  */branches*) body='[{"name":"main","commit":{"sha":"aaa"}},{"name":"old/x","commit":{"sha":"bbb"}}]' ;;
  */commits/aaa*) body='{"commit":{"committer":{"date":"2026-11-30T00:00:00Z"}}}' ;;
  */commits/bbb*) body='{"commit":{"committer":{"date":"2026-01-01T00:00:00Z"}}}' ;;
  */pulls*) body='[]' ;;
  */issues*) body='[{"number":1},{"number":2,"pull_request":{}}]' ;;
  *) body='{}'; code=404 ;;
esac
[ -n "$out" ] && printf '%s' "$body" > "$out"
printf '%s' "$code"
STUB
  chmod +x "$STUB_DIR/curl"
}
teardown() { common_teardown; }

@test "gh_stale_label: boundary and unknown" {
  srun gh 'gh_stale_label 90 90; gh_stale_label 89 90; gh_stale_label -1 90'
  [ "$output" = $'YES\nNO\nUNKNOWN' ]
}

@test "gh_age_days counts whole days" {
  srun gh 'gh_age_days 2026-11-30T00:00:00Z "$ICECTL_NOW_EPOCH"'
  [ "$output" = "1" ]
}

@test "gh_valid_owner rejects spaces and leading dash" {
  srun gh 'gh_valid_owner "bad owner"'
  [ "$status" -ne 0 ]
  srun gh 'gh_valid_owner -x'
  [ "$status" -ne 0 ]
  srun gh 'gh_valid_owner my-org'
  [ "$status" -eq 0 ]
}

@test "gh_urlencode encodes slashes" {
  srun gh 'gh_urlencode old/x'
  [ "$output" = "old%2Fx" ]
}

@test "csv report: header, newest push first, stale flag" {
  run "$ICECTL" gh audit -o acme --out-dir "$OUT"
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$OUT/audit-report.csv")" -eq 3 ]
  [[ "$(sed -n 2p "$OUT/audit-report.csv")" == '"repoA"'* ]]
  [[ "$(sed -n 3p "$OUT/audit-report.csv")" == *'"YES"'* ]]
}

@test "issue count excludes pull requests" {
  run "$ICECTL" gh audit -o acme -f json --out-dir "$OUT"
  [ "$status" -eq 0 ]
  jq -e 'all(.[]; .open_issues == 1)' "$OUT/audit-report.json"
}

@test "json report is valid with the expected fields" {
  run "$ICECTL" gh audit -o acme -f json --out-dir "$OUT"
  jq -e 'length == 2 and .[1].stale == "YES" and .[0].stale_branches == 1' "$OUT/audit-report.json"
}

@test "markdown report has one row per repository" {
  run "$ICECTL" gh audit -o acme -f md --out-dir "$OUT"
  [ "$(grep -c '^| repo' "$OUT/audit-report.md")" -eq 2 ]
}

@test "--dry-run prints the report and writes no file" {
  run --separate-stderr "$ICECTL" --dry-run gh audit -o acme --out-dir "$OUT"
  [ "$status" -eq 0 ]
  [[ "$output" == "Repository,Visibility"* ]]
  [ -z "$(ls -A "$OUT")" ]
}

@test "--dry-run-cleanup prints encoded DELETE commands, token unexpanded" {
  run --separate-stderr "$ICECTL" gh audit -o acme --dry-run-cleanup --out-dir "$OUT"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'old%2Fx' <<<"$output")" -eq 2 ]
  grep -qF 'Bearer $GITHUB_TOKEN' <<<"$output"
}

@test "the token never appears in output" {
  run "$ICECTL" --debug gh audit -o acme --out-dir "$OUT"
  [[ "$output" != *s3cr3t-token* ]]
  ! grep -rq s3cr3t-token "$OUT"
}

@test "missing token exits 1" {
  unset GITHUB_TOKEN
  run env ICECTL_GH_TOKEN_FILE=/nonexistent "$ICECTL" gh audit -o acme
  [ "$status" -eq 1 ]
}

@test "API failure exits 1" {
  STUB_FAIL=1 run "$ICECTL" gh audit -o acme --out-dir "$OUT"
  [ "$status" -eq 1 ]
}

@test "usage errors exit 2" {
  run "$ICECTL" gh audit
  [ "$status" -eq 2 ]
  run "$ICECTL" gh audit -o 'bad owner'
  [ "$status" -eq 2 ]
  run "$ICECTL" gh audit -o acme -d 0
  [ "$status" -eq 2 ]
  run "$ICECTL" gh audit -o acme -f xml
  [ "$status" -eq 2 ]
}
