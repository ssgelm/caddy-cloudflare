#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

export PATH="/usr/lib/go-1.26/bin:$PATH"
export GOTOOLCHAIN=local

version=$(packaging/version.sh)
changelog_version=$(dpkg-parsechangelog -SVersion)
if [ "$version" != "$changelog_version" ]; then
    echo "Update debian/changelog to $version (currently $changelog_version)." >&2
    exit 1
fi

dpkg-buildpackage -us -uc -b
arch=$(dpkg --print-architecture)
mkdir -p dist
cp "../caddy-cloudflare_${version}_${arch}.deb" dist/

# Don't publish a package if the upstream Cloudflare provider isn't present.
dpkg-deb -x "dist/caddy-cloudflare_${version}_${arch}.deb" _build/check-package
_build/check-package/usr/bin/caddy version
_build/check-package/usr/bin/caddy list-modules | grep -Fx dns.providers.cloudflare
