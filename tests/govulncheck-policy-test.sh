#!/bin/sh
# Test the policy without network access or a live vulnerability database.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export FIXTURE="$tmp/input.json"
export SCANNER_STATUS=0
cat > "$tmp/scanner" <<'MOCK'
#!/bin/sh
set -eu
test "$1" = -format=json
test "$2" = -scan=symbol
cat "$FIXTURE"
exit "$SCANNER_STATUS"
MOCK
chmod +x "$tmp/scanner"

config() {
    printf '%s\n' '{"config":{"protocol_version":"v1.0.0","scan_level":"symbol","scan_mode":"source"}}' > "$FIXTURE"
}

run() {
    expected=$1
    shift
    actual=0
    tests/govulncheck-policy.sh "$tmp/scanner" "$@" > "$tmp/log" 2>&1 || actual=$?
    if [ "$actual" -ne "$expected" ]; then
        cat "$tmp/log" >&2
        echo "Expected exit $expected, got $actual" >&2
        exit 1
    fi
}

config
run 0 ./...
grep -q 'No applicable vulnerabilities with fixes available' "$tmp/log"

# Fixable module/package findings are informational; a called unfixed
# vulnerability is also informational, even if an advisory spans modules.
cat >> "$FIXTURE" <<'JSON'
{"finding":{"osv":"GO-TEST-1","trace":[{"module":"example.org/old","version":"v1.0.0"}]}}
{"finding":{"osv":"GO-TEST-1","trace":[{"module":"example.org/old","version":"v1.0.0","package":"example.org/old","function":"Decode"},{"module":"example.org/app","function":"main"}]}}
{"finding":{"osv":"GO-TEST-1","fixed_version":"v2.0.0","trace":[{"module":"example.org/other","version":"v1.0.0","package":"example.org/other"}]}}
{"finding":{"osv":"GO-TEST-2","fixed_version":"v1.1.0","trace":[{"module":"example.org/unused","version":"v1.0.0"}]}}
JSON
run 0 ./...
grep -q 'GO-TEST-1 (symbol): example.org/old@v1.0.0, fix: not available' "$tmp/log"
grep -q 'GO-TEST-1 (package): example.org/other@v1.0.0, fix: v2.0.0' "$tmp/log"
grep -q 'GO-TEST-2 (module)' "$tmp/log"
test "$(grep -c 'example.org/old@' "$tmp/log")" -eq 1

# Once a fixed version is reported for a called symbol, fail.
cat >> "$FIXTURE" <<'JSON'
{"finding":{"osv":"GO-TEST-3","fixed_version":"v1.2.0","trace":[{"module":"example.org/fixed","version":"v1.0.0","package":"example.org/fixed","function":"Parse"},{"module":"example.org/app","function":"main"}]}}
JSON
run 1 ./...
grep -q 'GO-TEST-3 (symbol): example.org/fixed@v1.0.0, fix: v1.2.0' "$tmp/log"
grep -q 'Applicable vulnerabilities with fixes are available' "$tmp/log"

# Binary symbol findings have a single frame; include standard library cases.
printf '%s\n' '{"config":{"protocol_version":"v1.0.0","scan_level":"symbol","scan_mode":"binary"}}' > "$FIXTURE"
cat >> "$FIXTURE" <<'JSON'
{"finding":{"osv":"GO-TEST-4","fixed_version":"","trace":[{"module":"stdlib","version":"v1.26.0","package":"net/http","function":"Serve"}]}}
JSON
run 0 -mode=binary ./caddy
cat >> "$FIXTURE" <<'JSON'
{"finding":{"osv":"GO-TEST-5","fixed_version":"v1.26.2","trace":[{"module":"stdlib","version":"v1.26.0","package":"net/http","function":"Serve"}]}}
JSON
run 1 -mode=binary ./caddy

# A scanner error must propagate even if it writes valid JSON before failing.
config
SCANNER_STATUS=3
run 3 ./...
SCANNER_STATUS=0
# An empty or invalid scan must not pass.
: > "$FIXTURE"
if tests/govulncheck-policy.sh "$tmp/scanner" ./... >/dev/null 2>&1; then
    echo "Empty scan incorrectly passed" >&2
    exit 1
fi
config
printf '%s\n' '{invalid' >> "$FIXTURE"
if tests/govulncheck-policy.sh "$tmp/scanner" ./... >/dev/null 2>&1; then
    echo "Invalid JSON incorrectly passed" >&2
    exit 1
fi
echo "Vulnerability policy tests passed."
