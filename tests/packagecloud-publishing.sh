#!/bin/sh
# Exercise publishing without contacting Packagecloud or using credentials.
set -eu
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
version=2.11.9+cloudflare0.2.4-1
mkdir -p "$root/pkg/DEBIAN" "$root/artifacts" "$root/bin" "$root/state"
for arch in amd64 arm64; do
    cat > "$root/pkg/DEBIAN/control" <<CONTROL
Package: caddy-cloudflare
Version: $version
Architecture: $arch
Maintainer: Test <test@example.invalid>
Description: Publishing fixture
CONTROL
    dpkg-deb --root-owner-group --build "$root/pkg" \
        "$root/artifacts/caddy-cloudflare_${version}_${arch}.deb" >/dev/null
done
packaging/validate-artifacts.sh "$version" "$root/artifacts" "$root/bundle"
cat > "$root/bin/curl" <<'MOCK'
#!/bin/sh
set -eu
package=
distro=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --disable|--silent|--show-error) shift ;;
        --proto|--connect-timeout|--max-time|--write-out) shift 2 ;;
        --user) test "$2" = fixture-token:; shift 2 ;;
        --output) response=$2; shift 2 ;;
        --form-string) distro=$2; shift 2 ;;
        --form) package=${2#package\[package_file\]=@}; shift 2 ;;
        https://packagecloud.io/api/v1/*) url=$1; shift ;;
        *) echo "Unexpected curl argument: $1" >&2; exit 1 ;;
    esac
done
api=https://packagecloud.io/api/v1
repo=$api/repos/ssgelm/misc
case "$url" in
    "$api/distributions.json")
        echo '{"deb":[{"index_name":"debian","versions":[{"id":123,"index_name":"trixie"}]}]}' > "$response"
        echo 200 ;;
    "$repo/package/deb/debian/trixie/caddy-cloudflare/"*/2.11.9%2Bcloudflare0.2.4-1.json)
        arch=${url%/*}
        arch=${arch##*/}
        if [ "${MOCK_LOOKUP_ERROR:-}" = "$arch" ]; then
            echo 401
        elif [ -f "$MOCK_STATE/$arch.json" ]; then
            cp "$MOCK_STATE/$arch.json" "$response"
            echo 200
        else
            echo 404
        fi ;;
    "$repo/packages.json")
        test "$distro" = 'package[distro_version_id]=123'
        arch=$(dpkg-deb -f "$package" Architecture)
        test ! -e "$MOCK_STATE/$arch.json"
        sha=$(sha256sum "$package" | cut -d ' ' -f 1)
        jq -n --arg arch "$arch" --arg sha "$sha" --arg file "$(basename "$package")" \
            '{name:"caddy-cloudflare",distro_version:"debian/trixie",repository:"misc",architecture:$arch,filename:$file,sha256sum:$sha}' \
            > "$MOCK_STATE/$arch.json"
        cp "$MOCK_STATE/$arch.json" "$response"
        echo "$arch" >> "$MOCK_STATE/uploads"
        echo 201 ;;
    *) echo "Unexpected URL: $url" >&2; exit 1 ;;
esac
MOCK
chmod +x "$root/bin/curl"
export MOCK_STATE="$root/state"
export PATH="$root/bin:$PATH"
export PACKAGECLOUD_TOKEN=fixture-token

publish() {
    packaging/publish-packagecloud.sh "$version" "$root/bundle"
}

expect_failure() {
    if publish; then
        echo "Unexpected successful publishing: $1" >&2
        exit 1
    fi
}

publish
test "$(cat "$MOCK_STATE/uploads")" = "$(printf 'amd64\narm64')"
publish
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 2
rm "$MOCK_STATE/arm64.json"
publish
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3
test "$(tail -n 1 "$MOCK_STATE/uploads")" = arm64

# A conflicting arm64 package must prevent even a missing amd64 upload.
rm "$MOCK_STATE/amd64.json"
cp "$MOCK_STATE/arm64.json" "$root/arm64.json"
jq '.sha256sum = "different"' "$root/arm64.json" > "$MOCK_STATE/arm64.json"
expect_failure 'conflicting package'
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3
cp "$root/arm64.json" "$MOCK_STATE/arm64.json"
export MOCK_LOOKUP_ERROR=arm64
expect_failure 'API error'
unset MOCK_LOOKUP_ERROR
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3

cp "$root/bundle/SHA256SUMS" "$root/checksums"
echo 'invalid' > "$root/bundle/SHA256SUMS"
expect_failure 'invalid manifest'
cp "$root/checksums" "$root/bundle/SHA256SUMS"
unset PACKAGECLOUD_TOKEN
expect_failure 'missing token'
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3
echo "Packagecloud publishing checks passed."
