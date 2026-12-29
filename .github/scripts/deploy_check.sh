#!/usr/bin/env bash
# A short look at the live site after a deploy (#284): each page answers 200
# and holds something only the right page would. Prints one line a page, and
# writes the failed ones to $GITHUB_OUTPUT as "failures" (empty when all is
# well). Always exits 0: the workflow reports a failure in an issue.
#
#   SITE=https://nuclear-directory.org .github/scripts/deploy_check.sh
#
# Read-only, no account: the sign-in page is opened, never submitted.
set -uo pipefail
SITE="${SITE:-https://nuclear-directory.org}"
TRIES="${TRIES:-3}"
WAIT="${WAIT:-20}" # seconds between tries
failures=""
body=$(mktemp)
trap 'rm -f "$body"' EXIT

fail() { echo "FAIL $1: $2 ($3)"; failures+="- $1: $2 ($3)"$'\n'; }

# check NAME PATH MARKER...: every marker (a basic regex) must be in the page.
# The page stays in $body for the caller.
check() {
  local name="$1" url="$SITE$2" try code ended marker problem=""
  shift 2
  for ((try = 1; try <= TRIES; try++)); do
    : > "$body"
    ended=0
    code=$(curl -s -o "$body" -w '%{http_code}' --max-time 20 -A 'nd-deploy-check/1' "$url") || ended=$?
    problem=""
    if [ "$code" != 200 ]; then
      problem="HTTP $code"
    elif [ "$ended" != 0 ]; then
      problem="answered 200 but the page didn't finish loading (curl exit $ended)"
    else
      for marker in "$@"; do
        grep -q -- "$marker" "$body" || { problem="answered 200 without \"$marker\""; break; }
      done
    fi
    [ -z "$problem" ] && { echo "ok   $name ($url)"; return 0; }
    [ "$try" -lt "$TRIES" ] && sleep "$WAIT"
  done
  fail "$name" "$problem" "$url"
  return 1
}

# The first page of a kind in the sitemap, as a path. The sitemap names the
# site by the host it was asked on, so only the path is kept.
first_page() { grep -o "<loc>[^<]*/$1/[^<]*</loc>" <<< "$sitemap" | head -1 | sed -E "s#.*(/$1/[^<]*)</loc>#\1#"; }

check "health check" /up "green"
check "home page" / "<h1" "Nuclear Directory"
check "companies list" /companies "<h1" 'href="/companies/'
check "snapshot" /api/snapshot.json '"totalEntries":[1-9]'
check "admin sign-in page" /admin/session/sign-in 'type="password"'

sitemap=""
check "sitemap" /sitemap.xml "<loc>" && sitemap=$(cat "$body")
if [ -n "$sitemap" ]; then
  company=$(first_page companies)
  plant=$(first_page plants)
  if [ -n "$company" ]; then
    check "a company page" "$company" "<h1" 'property="og:title" content="[^"]' 'property="og:description" content="[^"]' 'property="og:image" content="http'
  else
    fail "a company page" "none in the sitemap" "$SITE/sitemap.xml"
  fi
  if [ -n "$plant" ]; then
    check "a plant page" "$plant" "<h1"
  else
    fail "a plant page" "none in the sitemap" "$SITE/sitemap.xml"
  fi
fi

{
  echo 'failures<<END_OF_FAILURES'
  printf '%s' "$failures"
  echo 'END_OF_FAILURES'
} >> "${GITHUB_OUTPUT:-/dev/null}"
exit 0
