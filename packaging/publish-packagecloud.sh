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
[ -n "${PACKAGECLOUD_REPOSITORY:-}" ] || fail "PACKAGECLOUD_REPOSITORY is not configured."

# Require an owner/repository slug (not an arbitrary URL or path).
case "$PACKAGECLOUD_REPOSITORY" in
    */*) ;;
    *) fail "PACKAGECLOUD_REPOSITORY must be an owner/repository slug." ;;
esac
owner=${PACKAGECLOUD_REPOSITORY%%/*}
repository=${PACKAGECLOUD_REPOSITORY#*/}
case "$owner" in
    ''|*[!a-zA-Z0-9_-]*) fail "Invalid Packagecloud repository owner." ;;
esac
case "$repository" in
    ''|*[!a-zA-Z0-9_-]*) fail "Invalid Packagecloud repository name." ;;
esac
repo=$api/repos/$PACKAGECLOUD_REPOSITORY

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
    jq -e --arg file "$filename" --arg arch "$arch" --arg sha "$sha" --arg repository "$repository" '
        .name == "caddy-cloudflare" and .distro_version == "debian/trixie"
        and .repository == $repository and .filename == $file
        and .architecture == $arch and .sha256sum == $sha
    ' "$response" >/dev/null
}

# List only this package, distro and architecture, in bounded pages.
# Check both architectures before uploading or deleting anything: an old
# release rerun must not reintroduce an older version.
scan_versions() {
    phase=$1
    : > "$tmp/prune"
    for arch in amd64 arm64; do
        page=1
        found=false
        while :; do
            status=$(request "$repo/package/deb/debian/trixie/caddy-cloudflare/$arch/versions.json?per_page=30&page=$page")
            if [ "$status" = 404 ] && [ "$phase" = preflight ] && [ "$page" = 1 ]; then
                break
            fi
            [ "$status" = 200 ] || fail "Version listing failed for $arch (HTTP $status)."
            jq -r --arg arch "$arch" --arg repo_path "/$PACKAGECLOUD_REPOSITORY" '
                if type != "array" or any(.[]; .name != "caddy-cloudflare"
                    or .distro_version != "debian/trixie" or .architecture != $arch
                    or .type != "deb" or .repository_html_url != $repo_path
                    or (.epoch // 0) != 0
                    or (.filename | type != "string")
                    or (.filename | test("[^a-zA-Z0-9_.+~-]"))
                    or (.filename | test("^caddy-cloudflare_[0-9][a-zA-Z0-9.+~-]*_" + $arch + "[.]deb$") | not))
                then error("Unexpected package listing")
                else .[].filename end
            ' "$response" > "$tmp/filenames" || fail "Invalid version listing for $arch."
            while IFS= read -r old_file; do
                old_version=${old_file#caddy-cloudflare_}
                old_version=${old_version%_$arch.deb}
                dpkg --validate-version "$old_version" || fail "Invalid package version: $old_file"
                if [ "$old_version" = "$version" ]; then
                    found=true
                elif dpkg --compare-versions "$old_version" lt "$version"; then
                    printf '%s\n' "$old_file" >> "$tmp/prune"
                else
                    fail "Refusing to publish $version: $old_file is not older."
                fi
            done < "$tmp/filenames"
            [ "$(wc -l < "$tmp/filenames")" -ge 30 ] || break
            page=$((page + 1))
            [ "$page" -le 100 ] || fail "Too many version listing pages."
        done
        if [ "$phase" = cleanup ] && [ "$found" != true ]; then
            fail "New package is missing from the version listing for $arch."
        fi
    done
}

scan_versions preflight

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

# Packagecloud indexes uploads asynchronously. Do not remove the previous
# packages until both replacements have been indexed and their hashes match.
for arch in amd64 arm64; do
    package_fields "$arch"
    attempt=1
    while :; do
        status=$(request "$repo/package/deb/debian/trixie/caddy-cloudflare/$arch/$encoded_version.json")
        case "$status" in
            200)
                verify_response || fail "Packagecloud package differs: $filename"
                if jq -e '.indexed == true' "$response" >/dev/null; then
                    break
                fi
                ;;
            404) ;;
            *) fail "Index status lookup failed for $filename (HTTP $status)." ;;
        esac
        [ "$attempt" -lt 20 ] || fail "Timed out waiting for Packagecloud to index $filename."
        attempt=$((attempt + 1))
        sleep 15
    done
    echo "Indexed: $filename"
done

# Recheck the complete scope before the first deletion. A rerun can resume
# interrupted cleanup without deleting the current version or other packages.
scan_versions cleanup
while IFS= read -r old_file; do
    encoded_filename=$(jq -nr --arg file "$old_file" '$file | @uri')
    status=$(request --request DELETE "$repo/debian/trixie/$encoded_filename")
    [ "$status" = 200 ] || fail "Removing $old_file failed (HTTP $status)."
    echo "Removed superseded package: $old_file"
done < "$tmp/prune"
