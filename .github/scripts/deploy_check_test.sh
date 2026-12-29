#!/usr/bin/env bash
# Tests for .github/scripts/deploy_check.sh (#284), with a stand-in curl that
# answers from files, so nothing leaves the machine. Run by CI (blueprint job).
set -euo pipefail
cd "$(dirname "$0")/../.."
fail=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3], got [$2]"; fail=1; fi; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
# A page is the file named after its path, with / as _. No file is a 502. A
# file of the same name and .cut makes it time out part-way, as curl does.
cat > "$work/bin/curl" <<'CURL'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; https://*) url="$1" ;; esac; shift; done
path="${url#https://site.test}"
echo "$path" >> "$PAGES/../asked"
page="$PAGES/${path//\//_}"
if [ -f "$page" ]; then cat "$page" > "$out"; printf 200; else printf 502; fi
[ ! -f "$page.cut" ] || exit 28
CURL
chmod +x "$work/bin/curl"

good_site() {
  rm -rf "$work/pages" "$work/asked"; mkdir "$work/pages"
  cd "$work/pages"
  echo '<body style="background-color: green">' > _up
  echo '<h1>Nuclear Directory</h1>' > _
  echo '<h1>Companies</h1><a href="/companies/acme">' > _companies
  echo '{"totalEntries":412}' > _api_snapshot.json
  echo '<input type="password">' > _admin_session_sign-in
  printf '%s\n' '<loc>https://site.test/companies</loc>' '<loc>https://site.test/companies/acme</loc>' \
    '<loc>https://site.test/companies/zeta</loc>' '<loc>https://site.test/plants/one</loc>' > _sitemap.xml
  echo '<meta property="og:title" content="Acme"><meta property="og:description" content="Fuel"><meta property="og:image" content="https://site.test/a.png"><h1>Acme</h1>' > _companies_acme
  echo '<h1>Plant One</h1>' > _plants_one
  cd - > /dev/null
}
# The failures the script reports, one a line, without the closing marker.
run() {
  : > "$work/output"
  PATH="$work/bin:$PATH" PAGES="$work/pages" SITE=https://site.test TRIES=2 WAIT=0 GITHUB_OUTPUT="$work/output" \
    .github/scripts/deploy_check.sh > "$work/log"
  sed '1d;$d' "$work/output"
}

good_site
check "a healthy site has no failures" "$(run)" ""
check "it asks for eight pages, once each" "$(wc -l < "$work/asked" | tr -d ' ')" "8"

good_site; rm "$work/pages/_plants_one"
check "a page that is down is named with its address" "$(run)" "- a plant page: HTTP 502 (https://site.test/plants/one)"
check "it is tried again before it counts" "$(grep -c '^/plants/one$' "$work/asked")" "2"

good_site; touch "$work/pages/_plants_one.cut"
check "a page cut off part-way fails, though it answered 200" "$(run)" \
  "- a plant page: answered 200 but the page didn't finish loading (curl exit 28) (https://site.test/plants/one)"

good_site; sed -i 's/og:image/og:other/' "$work/pages/_companies_acme"
check "a company page without its preview picture fails" "$(run)" \
  '- a company page: answered 200 without "property="og:image" content="http" (https://site.test/companies/acme)'

good_site; echo '{"totalEntries":0}' > "$work/pages/_api_snapshot.json"
check "an empty directory fails" "$(run | cut -d: -f1)" "- snapshot"

good_site; echo '<loc>https://site.test/companies/acme</loc>' > "$work/pages/_sitemap.xml"
check "a sitemap with no plants fails" "$(run)" "- a plant page: none in the sitemap (https://site.test/sitemap.xml)"

good_site; rm "$work/pages"/*
check "a site that is down fails the six fixed pages" "$(run | wc -l | tr -d ' ')" "6"

exit $fail
