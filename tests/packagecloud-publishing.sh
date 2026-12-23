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
method=GET
while [ "$#" -gt 0 ]; do
    case "$1" in
        --disable|--silent|--show-error) shift ;;
        --proto|--connect-timeout|--max-time|--write-out) shift 2 ;;
        --user) test "$2" = fixture-token:; shift 2 ;;
        --output) response=$2; shift 2 ;;
        --request) method=$2; shift 2 ;;
        --form-string) distro=$2; shift 2 ;;
        --form) package=${2#package\[package_file\]=@}; shift 2 ;;
        https://packagecloud.io/api/v1/*) url=$1; shift ;;
        *) echo "Unexpected curl argument: $1" >&2; exit 1 ;;
    esac
done
api=https://packagecloud.io/api/v1
repo=$api/repos/example-owner/example-repository
case "$url" in
    "$api/distributions.json")
        echo '{"deb":[{"index_name":"debian","versions":[{"id":123,"index_name":"trixie"}]}]}' > "$response"
        echo 200 ;;
    "$repo/package/deb/debian/trixie/caddy-cloudflare/"*/versions.json?per_page=30\&page=1)
        arch=${url%/*}
        arch=${arch##*/}
        set --
        for file in "$MOCK_STATE/$arch.json" "$MOCK_STATE"/old-*_"$arch".json; do
            [ ! -f "$file" ] || set -- "$@" "$file"
        done
        if [ "$#" -eq 0 ]; then
            echo '[]' > "$response"
        else
            jq -s '.' "$@" > "$response"
        fi
        echo 200 ;;
    "$repo/debian/trixie/caddy-cloudflare_"*.deb)
        test "$method" = DELETE
        test -f "$MOCK_STATE/amd64.json" && test -f "$MOCK_STATE/arm64.json"
        test -z "${MOCK_UNINDEXED:-}"
        filename=$(basename "$url" | sed 's/%2B/+/g')
        file="$MOCK_STATE/old-${filename%.deb}.json"
        test -f "$file"
        rm "$file"
        echo "$filename" >> "$MOCK_STATE/deletes"
        echo 200 ;;
    "$repo/package/deb/debian/trixie/caddy-cloudflare/"*/2.11.9%2Bcloudflare0.2.4-1.json)
        arch=${url%/*}
        arch=${arch##*/}
        if [ "${MOCK_LOOKUP_ERROR:-}" = "$arch" ]; then
            echo 401
        elif [ -f "$MOCK_STATE/$arch.json" ]; then
            if [ "${MOCK_UNINDEXED:-}" = "$arch" ]; then
                jq '.indexed = false' "$MOCK_STATE/$arch.json" > "$response"
            else
                cp "$MOCK_STATE/$arch.json" "$response"
            fi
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
            '{name:"caddy-cloudflare",distro_version:"debian/trixie",repository:"example-repository",repository_html_url:"/example-owner/example-repository",type:"deb",epoch:0,indexed:true,architecture:$arch,filename:$file,sha256sum:$sha}' \
            > "$MOCK_STATE/$arch.json"
        cp "$MOCK_STATE/$arch.json" "$response"
        echo "$arch" >> "$MOCK_STATE/uploads"
        echo 201 ;;
    *) echo "Unexpected URL: $url" >&2; exit 1 ;;
esac
MOCK
# Avoid real waiting when testing the indexing timeout.
printf '#!/bin/sh\nexit 0\n' > "$root/bin/sleep"
chmod +x "$root/bin/curl" "$root/bin/sleep"
export MOCK_STATE="$root/state"
export PATH="$root/bin:$PATH"
export PACKAGECLOUD_TOKEN=fixture-token
export PACKAGECLOUD_REPOSITORY=example-owner/example-repository

publish() {
    packaging/publish-packagecloud.sh "$version" "$root/bundle"
}

expect_failure() {
    if publish; then
        echo "Unexpected successful publishing: $1" >&2
        exit 1
    fi
}

seed_version() {
    old_arch=$1
    old_version=$2
    old_filename="caddy-cloudflare_${old_version}_${old_arch}.deb"
    jq -n --arg arch "$old_arch" --arg file "$old_filename" \
        '{name:"caddy-cloudflare",distro_version:"debian/trixie",repository_html_url:"/example-owner/example-repository",type:"deb",epoch:0,indexed:true,architecture:$arch,filename:$file}' \
        > "$MOCK_STATE/old-${old_filename%.deb}.json"
}

old_version=2.11.9+cloudflare0.2.4-0
seed_version amd64 "$old_version"
seed_version arm64 "$old_version"
touch "$MOCK_STATE/unrelated-package.json"

export MOCK_UNINDEXED=arm64
expect_failure 'new arm64 package not indexed'
test ! -e "$MOCK_STATE/deletes"
test -f "$MOCK_STATE/old-caddy-cloudflare_${old_version}_amd64.json"
test -f "$MOCK_STATE/old-caddy-cloudflare_${old_version}_arm64.json"
unset MOCK_UNINDEXED

publish
test "$(wc -l < "$MOCK_STATE/deletes")" -eq 2
test -f "$MOCK_STATE/unrelated-package.json"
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

# A newer version on either architecture must block an old release rerun.
seed_version arm64 2.11.9+cloudflare0.2.4-10
expect_failure 'newer version already published'
test "$(wc -l < "$MOCK_STATE/deletes")" -eq 2
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3
rm "$MOCK_STATE/old-caddy-cloudflare_2.11.9+cloudflare0.2.4-10_arm64.json"

# Unexpected list entries are not deletion candidates.
seed_version amd64 "$old_version"
old_file="$MOCK_STATE/old-caddy-cloudflare_${old_version}_amd64.json"
jq '.distro_version = "debian/bookworm"' "$old_file" > "$root/invalid.json"
mv "$root/invalid.json" "$old_file"
expect_failure 'unexpected package listing'
test "$(wc -l < "$MOCK_STATE/deletes")" -eq 2
rm "$old_file"

export MOCK_LOOKUP_ERROR=arm64
expect_failure 'API error'
unset MOCK_LOOKUP_ERROR
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3

cp "$root/bundle/SHA256SUMS" "$root/checksums"
echo 'invalid' > "$root/bundle/SHA256SUMS"
expect_failure 'invalid manifest'
cp "$root/checksums" "$root/bundle/SHA256SUMS"
unset PACKAGECLOUD_REPOSITORY
expect_failure 'missing repository'
export PACKAGECLOUD_REPOSITORY=example-owner/../example-repository
expect_failure 'invalid repository'
export PACKAGECLOUD_REPOSITORY=example-owner/example-repository
unset PACKAGECLOUD_TOKEN
expect_failure 'missing token'
test "$(wc -l < "$MOCK_STATE/uploads")" -eq 3
echo "Packagecloud publishing checks passed."
