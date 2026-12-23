#!/bin/sh
# Publish only the validated packages for one release to Packagecloud.
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 VERSION RELEASE_DIRECTORY" >&2
    exit 2
fi
version=$1
bundle=$2
api=https://packagecloud.io/api/v1
repo=$api/repos/ssgelm/misc
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
    echo "$*" >&2
    exit 1
}

# Revalidate package identities and verify the exact release manifest.
"$(dirname "$0")/validate-artifacts.sh" "$version" "$bundle" "$tmp/validated"
cmp -s "$bundle/SHA256SUMS" "$tmp/validated/SHA256SUMS" ||
    fail "Release checksum manifest does not match the packages."
[ -n "${PACKAGECLOUD_TOKEN:-}" ] || fail "PACKAGECLOUD_TOKEN is not configured."

response=$tmp/response.json
request() {
    curl --disable --silent --show-error --proto '=https' \
        --connect-timeout 20 --max-time 300 --user "$PACKAGECLOUD_TOKEN:" \
        --output "$response" --write-out '%{http_code}' "$@"
}

status=$(request "$api/distributions.json")
[ "$status" = 200 ] || fail "Distribution lookup failed (HTTP $status)."
distro_id=$(jq -er '
    [.deb[] | select(.index_name == "debian") | .versions[]
    | select(.index_name == "trixie") | .id]
    | select(length == 1) | .[0] | select(type == "number")
' "$response") || fail "Unable to identify Debian Trixie in Packagecloud."
encoded_version=$(jq -nr --arg v "$version" '$v | @uri')

package_fields() {
    arch=$1
    filename="caddy-cloudflare_${version}_${arch}.deb"
    package="$tmp/validated/$filename"
    sha=$(sha256sum "$package" | cut -d ' ' -f 1)
}

verify_response() {
    jq -e --arg file "$filename" --arg arch "$arch" --arg sha "$sha" '
        .name == "caddy-cloudflare" and .distro_version == "debian/trixie"
        and .repository == "misc" and .filename == $file
        and .architecture == $arch and .sha256sum == $sha
    ' "$response" >/dev/null
}

# Preflight both architectures before uploading either. A partial prior
# publication can be resumed, but a different binary at the same version
# must never be replaced.
for arch in amd64 arm64; do
    package_fields "$arch"
    status=$(request "$repo/package/deb/debian/trixie/caddy-cloudflare/$arch/$encoded_version.json")
    case "$status" in
        200)
            verify_response || fail "Existing Packagecloud package differs: $filename"
            echo "Already published with matching checksum: $filename"
            ;;
        404) touch "$tmp/upload-$arch" ;;
        *) fail "Package lookup failed for $filename (HTTP $status)." ;;
    esac
done

for arch in amd64 arm64; do
    [ -f "$tmp/upload-$arch" ] || continue
    package_fields "$arch"
    status=$(request \
        --form-string "package[distro_version_id]=$distro_id" \
        --form "package[package_file]=@$package" \
        "$repo/packages.json")
    [ "$status" = 201 ] || fail "Package upload failed for $filename (HTTP $status)."
    verify_response || fail "Packagecloud upload metadata or checksum differs: $filename"
    echo "Published: $filename"
done
