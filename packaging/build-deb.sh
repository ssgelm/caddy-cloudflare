#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

export CGO_ENABLED=0
export GOOS=linux
export GOTOOLCHAIN=local

arch=$(dpkg --print-architecture)
case "$arch" in
    amd64|arm64) export GOARCH=$arch ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac

version=$(packaging/version.sh)
dpkg --validate-version "$version"
source_date_epoch=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}
export SOURCE_DATE_EPOCH=$source_date_epoch

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
chmod 0755 "$stage"
doc="$stage/usr/share/doc/caddy-cloudflare"
mkdir -p "$stage/DEBIAN" "$stage/usr/bin" "$doc/third-party" dist

go mod verify
go build -mod=readonly -trimpath -buildvcs=false -ldflags='-s -w' -o "$stage/usr/bin/caddy" .
"$stage/usr/bin/caddy" version
"$stage/usr/bin/caddy" list-modules | grep -Fx dns.providers.cloudflare

# Save the resolved module versions, checksums, build information, and licenses
# for the dependencies linked into this binary.
install -m 0644 LICENSE "$doc/LICENSE"
install -m 0644 packaging/copyright "$doc/copyright"
install -m 0644 README.md "$doc/README.md"
install -m 0644 go.mod "$doc/go.mod"
install -m 0644 go.sum "$doc/go.sum"
go version -m "$stage/usr/bin/caddy" > "$doc/build-info.txt"
go list -mod=readonly -deps -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Version}}{{"\t"}}{{.Dir}}{{end}}{{end}}' . |
    sed '/^$/d' | LC_ALL=C sort -u > "$stage/modules.tmp"
while IFS="$(printf '\t')" read -r module module_version dir; do
    target="$doc/third-party/$module"
    mkdir -p "$target"
    printf '%s %s\n' "$module" "$module_version" > "$target/version"
    find "$dir" -maxdepth 1 -type f \( -iname 'LICENSE*' -o -iname 'LICENCE*' -o -iname 'COPYING*' \
        -o -iname 'NOTICE*' -o -iname 'PATENTS*' -o -iname 'AUTHORS*' -o -iname 'COPYRIGHT*' \) \
        -exec install -m 0644 '{}' "$target/" \;
done < "$stage/modules.tmp"
rm "$stage/modules.tmp"
install -m 0644 "$(go env GOROOT)/LICENSE" "$doc/third-party/Go-LICENSE"

for script in preinst postinst postrm; do
    install -m 0755 "packaging/$script" "$stage/DEBIAN/$script"
done

cat > "$stage/DEBIAN/control" <<CONTROL
Package: caddy-cloudflare
Version: $version
Architecture: $arch
Maintainer: Stephen Gelman <1139854+ssgelm@users.noreply.github.com>
Section: httpd
Priority: optional
Depends: caddy, init-system-helpers
Homepage: https://github.com/ssgelm/caddy-cloudflare
Description: Caddy web server with the Cloudflare DNS module
 Provides a custom Caddy binary with the Cloudflare DNS provider for ACME
 DNS-01 challenges. The distribution caddy package supplies the service,
 configuration, and other support files. Its executable is diverted while
 this package is installed.
CONTROL

(
    cd "$stage"
    find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums
)

package="dist/caddy-cloudflare_${version}_${arch}.deb"
dpkg-deb --root-owner-group --build "$stage" "$package"
printf 'Built %s\n' "$package"
