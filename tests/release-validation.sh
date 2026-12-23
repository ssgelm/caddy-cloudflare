#!/bin/sh
# Exercise validation with small, real Debian package fixtures.
set -eu
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
version=2.11.9+cloudflare0.2.4-1
artifacts="$root/artifacts"

make_package() {
    mkdir -p "$root/pkg/DEBIAN"
    cat > "$root/pkg/DEBIAN/control" <<CONTROL
Package: $2
Version: $3
Architecture: $1
Maintainer: Test <test@example.invalid>
Description: Release validation fixture
CONTROL
    dpkg-deb --root-owner-group --build "$root/pkg" "$4" >/dev/null
}

reset_artifacts() {
    rm -rf "$artifacts"
    mkdir -p "$artifacts"
    amd64="$artifacts/caddy-cloudflare_${version}_amd64.deb"
    arm64="$artifacts/caddy-cloudflare_${version}_arm64.deb"
    make_package amd64 caddy-cloudflare "$version" "$amd64"
    make_package arm64 caddy-cloudflare "$version" "$arm64"
}

expect_failure() {
    if packaging/validate-artifacts.sh "$version" "$artifacts" "$root/rejected"; then
        echo "Unexpected successful validation: $1" >&2
        exit 1
    fi
    test ! -e "$root/rejected"
}

reset_artifacts
packaging/validate-artifacts.sh "$version" "$artifacts" "$root/valid"
(cd "$root/valid" && sha256sum -c SHA256SUMS)
reset_artifacts
rm "$arm64"
expect_failure 'missing arm64'
reset_artifacts
cp "$amd64" "$artifacts/extra.deb"
expect_failure 'extra package'
reset_artifacts
mv "$arm64" "$artifacts/unexpected-name.deb"
expect_failure 'wrong filename'
reset_artifacts
make_package amd64 caddy-cloudflare "$version" "$arm64"
expect_failure 'duplicate amd64 disguised as arm64'
reset_artifacts
make_package arm64 other-package "$version" "$arm64"
expect_failure 'wrong package name'
reset_artifacts
make_package arm64 caddy-cloudflare '2.11.9+cloudflare0.2.4-2' "$arm64"
expect_failure 'wrong version'
echo "Release validation checks passed."
