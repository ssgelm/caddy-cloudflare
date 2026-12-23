#!/bin/sh
# Validate independent architecture artifacts before creating a release bundle.
set -eu

if [ "$#" -ne 3 ]; then
    echo "Usage: $0 VERSION ARTIFACT_DIRECTORY RELEASE_DIRECTORY" >&2
    exit 2
fi
version=$1
artifacts=$2
release=$3

fail() {
    echo "$*" >&2
    exit 1
}

[ -n "$version" ] || fail "Expected version must not be empty."
[ -d "$artifacts" ] || fail "Missing artifact directory: $artifacts"
count=$(find "$artifacts" -name '*.deb' | wc -l)
[ "$count" -eq 2 ] || fail "Expected exactly two .deb files, got $count."

for arch in amd64 arm64; do
    package="$artifacts/deb-$arch/caddy-cloudflare_${version}_${arch}.deb"
    [ -f "$package" ] && [ ! -L "$package" ] ||
        fail "Missing or invalid package: $package"
    [ "$(dpkg-deb -f "$package" Package)" = caddy-cloudflare ] ||
        fail "Unexpected Package field in $package"
    [ "$(dpkg-deb -f "$package" Version)" = "$version" ] ||
        fail "Unexpected Version field in $package"
    [ "$(dpkg-deb -f "$package" Architecture)" = "$arch" ] ||
        fail "Unexpected Architecture field in $package"
done

# Refuse an existing output directory so stale packages cannot be published.
mkdir "$release"
for arch in amd64 arm64; do
    install -m 0644 "$artifacts/deb-$arch/caddy-cloudflare_${version}_${arch}.deb" "$release/"
done
(cd "$release" && sha256sum ./*.deb > SHA256SUMS)
