#!/usr/bin/env bash
# GitHub repository audit for icectl (from Task 11). Read-only: never deletes anything.
# Settings: GITHUB_TOKEN or ICECTL_GH_TOKEN_FILE, ICECTL_GH_API_BASE, ICECTL_GH_STALE_DAYS,
#   ICECTL_GH_STALE_BRANCH_DAYS, ICECTL_GH_FORMAT, ICECTL_GH_OUT_DIR, ICECTL_RETRY_SLEEP
# Test override: ICECTL_NOW_EPOCH

gh_help() {
  cat <<'HELP'
icectl gh - GitHub repository audit

USAGE:
  icectl gh audit -o OWNER [OPTIONS]

OPTIONS:
  -o, --owner OWNER     GitHub user or organization (required)
  -d, --days N          Days without a push before a repo is stale (default: 90)
  -f, --format FMT      csv (default), md or json
  --out-dir DIR         Where to write audit-report.FMT (default: current directory)
  --dry-run-cleanup     Print (never run) curl DELETE commands for stale branches
  -h, --help            Show this help

TOKEN:
  Read from $GITHUB_TOKEN, else from ~/.config/ice/github.env (GITHUB_TOKEN=...).
  The token is never printed or logged.

NOTES:
  Stale branch = last commit older than ICECTL_GH_STALE_BRANCH_DAYS (default 60).
  Open PR and issue counts are capped at 100 per repository.
  --dry-run (global) prints the report to stdout instead of writing a file.

EXIT CODES:
  0 ok   1 runtime error (token, API)   2 usage error

EXAMPLES:
  icectl gh audit -o my-org -d 60 -f md
  icectl --dry-run gh audit -o my-org -f json | jq .
  icectl gh audit -o my-org --dry-run-cleanup
HELP
}

# gh_age_days ISO_TIMESTAMP NOW_EPOCH -> whole days since the timestamp
gh_age_days() {
  local ts
  ts="$(date -d "$1" +%s 2>/dev/null)" || return 1
  echo $((($2 - ts) / 86400))
}

# gh_stale_label AGE_DAYS THRESHOLD -> YES | NO | UNKNOWN (age < 0 means never pushed)
gh_stale_label() {
  if (($1 < 0)); then
    echo UNKNOWN
  elif (($1 >= $2)); then
    echo YES
  else
    echo NO
  fi
}

gh_valid_owner() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,38})$ ]]; }
gh_urlencode() { jq -rn --arg v "$1" '$v | @uri'; }

gh_load_token() {
  local f perm
  if [[ -z "${GITHUB_TOKEN:-}" ]]; then
    f="${ICECTL_GH_TOKEN_FILE:-$HOME/.config/ice/github.env}"
    if [[ ! -f "$f" ]]; then
      log_error "GitHub token not found: set GITHUB_TOKEN or create $f"
      return 1
    fi
    perm="$(stat -c %a "$f" 2>/dev/null || echo 600)"
    [[ "$perm" == 600 || "$perm" == 400 ]] || log_warn "Token file $f has mode $perm; chmod 600 it."
    # shellcheck source=/dev/null
    source "$f"
  fi
  if [[ -z "${GITHUB_TOKEN:-}" ]]; then
    log_error "GITHUB_TOKEN is empty."
    return 1
  fi
}

# _gh_call URL BODYFILE HDRFILE -> prints the final HTTP status; retries 429/5xx
_gh_call() {
  local url="$1" body="$2" hdrs="$3" status attempt=1 delay="${ICECTL_RETRY_SLEEP:-1}"
  local remaining reset wait_s
  while :; do
    status="$(curl -sS -D "$hdrs" -o "$body" -w '%{http_code}' --max-time 30 \
      -H "@$GH_AUTH" -H "Accept: application/vnd.github+json" "$url" 2>/dev/null)" || status=000
    remaining="$(awk 'tolower($1)=="x-ratelimit-remaining:"{gsub("\r","",$2);v=$2} END{print v}' "$hdrs" 2>/dev/null)"
    reset="$(awk 'tolower($1)=="x-ratelimit-reset:"{gsub("\r","",$2);v=$2} END{print v}' "$hdrs" 2>/dev/null)"
    if [[ "$remaining" =~ ^[0-9]+$ && "$reset" =~ ^[0-9]+$ ]] && ((remaining < 50)); then
      wait_s=$((reset - $(date +%s)))
      if ((wait_s > 0 && wait_s <= 3600)); then
        log_warn "Rate limit low ($remaining left). Waiting ${wait_s}s..."
        sleep "$wait_s"
      fi
    fi
    if ((attempt < 3)) && [[ "$status" == 429 || "$status" =~ ^5[0-9][0-9]$ || ("$status" == 403 && "$remaining" == 0) ]]; then
      log_warn "GitHub API returned HTTP $status. Retrying in ${delay}s..."
      sleep "$delay"
      delay=$((delay * 2))
      ((attempt += 1))
      continue
    fi
    echo "$status"
    return 0
  done
}

# gh_api URL [HEADERS_OUT] -> body on stdout; fails on non-2xx
gh_api() {
  local url="$1" hdr_out="${2:-}" b h st
  b="$GH_WORK/b.$RANDOM" h="$GH_WORK/h.$RANDOM"
  st="$(_gh_call "$url" "$b" "$h")"
  if [[ "$st" =~ ^2[0-9][0-9]$ ]]; then
    if [[ -n "$hdr_out" ]]; then cp "$h" "$hdr_out"; fi
    cat "$b"
    rm -f "$b" "$h"
    return 0
  fi
  log_error "GitHub API request failed (HTTP $st): $url"
  rm -f "$b" "$h"
  return 1
}

# gh_status URL -> HTTP status only
gh_status() {
  local b="$GH_WORK/b.$RANDOM" h="$GH_WORK/h.$RANDOM"
  _gh_call "$1" "$b" "$h"
  rm -f "$b" "$h"
}

# gh_jq URL FILTER DEFAULT -> filtered value, or DEFAULT when the call/filter fails
gh_jq() {
  local body
  if body="$(gh_api "$1")"; then
    jq -r "$2" <<<"$body" 2>/dev/null || echo "$3"
  else
    echo "$3"
  fi
}

# gh_fetch_repos OUTFILE ENDPOINT QUERY FILTER_OWNER: all pages merged into OUTFILE
gh_fetch_repos() {
  local out="$1" endpoint="$2" query="$3" filter="$4" page=1
  local hdr="$GH_WORK/page.hdr" bf="$GH_WORK/page.json"
  echo '[]' >"$out"
  while :; do
    gh_api "$endpoint?${query:+$query&}per_page=100&page=$page" "$hdr" >"$bf" || return 1
    if ! jq -e 'type == "array"' "$bf" >/dev/null 2>&1; then
      log_error "Invalid repository API response"
      return 1
    fi
    if [[ -n "$filter" ]]; then
      jq --arg o "$filter" '[.[] | select((.owner.login | ascii_downcase) == ($o | ascii_downcase))]' "$bf" >"$bf.f" && mv "$bf.f" "$bf"
    fi
    jq -s '.[0] + .[1]' "$out" "$bf" >"$out.tmp" && mv "$out.tmp" "$out"
    grep -qi 'rel="next"' "$hdr" || break
    ((page += 1))
  done
}

gh_audit_repo() {
  local repo="$1" name branch vis pushed age stale prs issues branches bcount
  local url bname sha cdate cage sb=0 enc pcode protected
  IFS=$'\t' read -r name branch vis pushed < <(jq -r \
    '[.name, .default_branch, (.visibility // (if .private then "private" else "public" end)), (.pushed_at // "")] | @tsv' <<<"$repo")
  if [[ -n "$pushed" ]]; then age="$(gh_age_days "$pushed" "$GH_NOW")" || age=-1; else age=-1; fi
  stale="$(gh_stale_label "$age" "$GH_DAYS")"
  url="$GH_API/repos/$GH_OWNER/$name"

  prs="$(gh_jq "$url/pulls?state=open&per_page=100" 'length' 0)"
  issues="$(gh_jq "$url/issues?state=open&per_page=100" '[.[] | select(has("pull_request") | not)] | length' 0)"
  branches="$(gh_api "$url/branches?per_page=100")" || branches='[]'
  bcount="$(jq 'length' <<<"$branches" 2>/dev/null || echo 0)"

  while IFS=$'\t' read -r bname sha; do
    [[ -n "$bname" ]] || continue
    cdate="$(gh_jq "$url/commits/$sha" '.commit.committer.date // empty' "")"
    if [[ -z "$cdate" ]]; then
      log_warn "Could not retrieve commit date for $name:$bname"
      continue
    fi
    cage="$(gh_age_days "$cdate" "$GH_NOW")" || continue
    if ((cage > GH_BRANCH_DAYS)); then
      ((sb += 1))
      log_info "Stale branch candidate: $name:$bname ($cage days old)"
      if ((GH_CLEANUP == 1)); then
        if [[ "$bname" == "$branch" ]]; then
          log_info "Skipping default branch: $bname"
        else
          enc="$(gh_urlencode "$bname")"
          # shellcheck disable=SC2016
          printf 'curl -X DELETE -H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json" "%s/repos/%s/%s/git/refs/heads/%s"\n' \
            "$GH_API" "$GH_OWNER" "$name" "$enc"
        fi
      fi
    fi
  done < <(jq -r '.[] | [.name, .commit.sha] | @tsv' <<<"$branches" 2>/dev/null)

  pcode="$(gh_status "$url/branches/$branch/protection")"
  case "$pcode" in
    200) protected=true ;;
    404) protected=false ;;
    *) protected=unknown ;;
  esac

  jq -nc --arg name "$name" --arg vis "$vis" --arg branch "$branch" --arg pushed "$pushed" \
    --arg stale "$stale" --arg protected "$protected" --argjson age "$age" \
    --argjson prs "$prs" --argjson issues "$issues" --argjson bcount "$bcount" --argjson sb "$sb" \
    '{repository: $name, visibility: $vis, default_branch: $branch, last_push: $pushed,
      days_since_push: $age, stale: $stale, open_prs: $prs, open_issues: $issues,
      branch_count: $bcount, stale_branches: $sb, protected: $protected}' >>"$GH_RESULTS"
  log_info "$name: stale=$stale prs=$prs issues=$issues branches=$bcount stale_branches=$sb protected=$protected"
}

# Report generators: read JSON-lines FILE, write the report to stdout
gh_report_csv() {
  echo "Repository,Visibility,Default Branch,Last Push,Days Since Push,Stale,Open PRs,Open Issues,Branch Count,Stale Branches,Protected"
  jq -sr 'sort_by(.last_push) | reverse | .[] |
    [.repository, .visibility, .default_branch, .last_push, .days_since_push, .stale,
     .open_prs, .open_issues, .branch_count, .stale_branches, .protected] | @csv' "$1"
}

gh_report_md() {
  echo "# GitHub Repository Audit"
  echo
  echo "| Repository | Visibility | Default Branch | Last Push | Days Since Push | Stale | Open PRs | Open Issues | Branch Count | Stale Branches | Protected |"
  echo "|---|---|---|---|---:|---|---:|---:|---:|---:|---|"
  jq -sr 'sort_by(.last_push) | reverse | .[] |
    "| \(.repository) | \(.visibility) | \(.default_branch) | \(.last_push) | \(.days_since_push) | \(.stale) | \(.open_prs) | \(.open_issues) | \(.branch_count) | \(.stale_branches) | \(.protected) |"' "$1"
}

gh_report_json() { jq -s 'sort_by(.last_push) | reverse' "$1"; }

_gh_audit_run() {
  local type login endpoint query="" filter="" repo count=0 gen ext
  type="$(gh_api "$GH_API/users/$GH_OWNER" | jq -r '.type // empty')"
  login="$(gh_api "$GH_API/user" | jq -r '.login // empty')"
  case "$type" in
    Organization) endpoint="$GH_API/orgs/$GH_OWNER/repos" ;;
    User)
      if [[ -n "$login" && "${GH_OWNER,,}" == "${login,,}" ]]; then
        endpoint="$GH_API/user/repos"
        query="visibility=all&affiliation=owner,collaborator,organization_member"
        filter="$GH_OWNER"
      else
        endpoint="$GH_API/users/$GH_OWNER/repos"
      fi
      ;;
    *)
      log_error "Unable to identify GitHub owner: $GH_OWNER"
      return 1
      ;;
  esac
  log_info "Owner: $GH_OWNER ($type), stale after $GH_DAYS days, format=$GH_FORMAT"

  gh_fetch_repos "$GH_WORK/repos.json" "$endpoint" "$query" "$filter" || return 1
  log_info "Repositories retrieved: $(jq length "$GH_WORK/repos.json")"

  GH_RESULTS="$GH_WORK/results.jsonl"
  : >"$GH_RESULTS"
  while IFS= read -r repo; do
    gh_audit_repo "$repo"
    ((count += 1))
  done < <(jq -c '.[]' "$GH_WORK/repos.json")

  case "$GH_FORMAT" in
    csv) gen=gh_report_csv ext=csv ;;
    md) gen=gh_report_md ext=md ;;
    json) gen=gh_report_json ext=json ;;
  esac
  if [[ "${ICECTL_DRY_RUN:-0}" == 1 ]]; then
    "$gen" "$GH_RESULTS"
    log_info "DRY-RUN: report printed above; no file written."
  else
    ensure_dir "$GH_OUT" || return 1
    "$gen" "$GH_RESULTS" >"$GH_OUT/audit-report.$ext"
    log_info "Report written: $GH_OUT/audit-report.$ext ($count repositories)"
  fi
}

gh_audit() {
  local owner="" days="${ICECTL_GH_STALE_DAYS:-90}" format="${ICECTL_GH_FORMAT:-csv}"
  local out_dir="${ICECTL_GH_OUT_DIR:-}" cleanup=0

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        gh_help
        return 0
        ;;
      --dry-run-cleanup)
        cleanup=1
        shift
        ;;
      -o | --owner | -d | --days | -f | --format | --out-dir)
        if (($# < 2)); then
          log_error "Option $1 requires a value."
          return 2
        fi
        case "$1" in
          -o | --owner) owner="$2" ;;
          -d | --days) days="$2" ;;
          -f | --format) format="$2" ;;
          *) out_dir="$2" ;;
        esac
        shift 2
        ;;
      *)
        log_error "Unknown argument: $1"
        return 2
        ;;
    esac
  done

  require_arg "$owner" "owner (-o)" || {
    gh_help >&2
    return 2
  }
  gh_valid_owner "$owner" || {
    log_error "Invalid GitHub owner name: $owner"
    return 2
  }
  [[ "$days" =~ ^[1-9][0-9]*$ ]] || {
    log_error "Stale days must be a positive integer."
    return 2
  }
  [[ "$format" =~ ^(csv|md|json)$ ]] || {
    log_error "Format must be csv, md or json."
    return 2
  }

  require_command curl || return 1
  require_command jq || return 1
  gh_load_token || return 1

  GH_OWNER="$owner" GH_DAYS="$days" GH_FORMAT="$format" GH_CLEANUP="$cleanup"
  GH_OUT="${out_dir:-.}"
  GH_API="${ICECTL_GH_API_BASE:-https://api.github.com}"
  GH_BRANCH_DAYS="${ICECTL_GH_STALE_BRANCH_DAYS:-60}"
  GH_NOW="${ICECTL_NOW_EPOCH:-$(date -u +%s)}"
  GH_WORK="$(mktemp -d)" || return 1
  GH_AUTH="$GH_WORK/auth"
  (
    umask 077
    printf 'Authorization: Bearer %s\n' "$GITHUB_TOKEN" >"$GH_AUTH"
  )

  local rc=0
  _gh_audit_run || rc=$?
  rm -rf "$GH_WORK"
  return "$rc"
}

cmd_gh() {
  local sub="${1:-}"
  case "$sub" in
    "" | -h | --help) gh_help ;;
    audit)
      shift
      gh_audit "$@"
      ;;
    *)
      log_error "Unknown gh subcommand: $sub"
      gh_help >&2
      return 2
      ;;
  esac
}
