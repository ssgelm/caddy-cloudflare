#!/bin/sh
# Run only in a disposable Debian Trixie container, from the repository root.
set -eu

case "${1:-}" in
    source) [ "$#" -eq 1 ] ;;
    binary) [ "$#" -eq 2 ] && [ -d "$2" ] ;;
    *) echo "Usage: $0 source | binary PACKAGE_DIRECTORY" >&2; exit 2 ;;
esac

export DEBIAN_FRONTEND=noninteractive
tests/enable-backports.sh
apt-get update
apt-get install -y --no-install-recommends ca-certificates golang-1.26-go jq

# Match the packaged application's toolchain and build configuration. Keep the
# scanner pin here so every workflow uses the same version.
export PATH="/usr/lib/go-1.26/bin:$PATH"
export GOTOOLCHAIN=local CGO_ENABLED=0 GOWORK=off
export GOFLAGS="-mod=readonly -buildvcs=false"
export GOBIN=/tmp/govulncheck-bin
go version
go install golang.org/x/vuln/cmd/govulncheck@v1.11.0
scanner="$GOBIN/govulncheck"

case "$1" in
    source)
        go mod download
        go mod verify
        tests/govulncheck-policy.sh "$scanner" ./...
        ;;
    binary)
        package_directory=$2
        tmp=$(mktemp -d)
        trap 'rm -rf "$tmp"' EXIT
        status=0
        for arch in amd64 arm64; do
            set -- "$package_directory"/*_"$arch".deb
            if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
                echo "Expected exactly one $arch package." >&2
                exit 1
            fi
            package=$1
            echo "Scanning $(basename "$package")"
            dpkg-deb -x "$package" "$tmp/$arch"
            tests/govulncheck-policy.sh "$scanner" -mode=binary "$tmp/$arch/usr/bin/caddy" || status=1
        done
        exit "$status"
        ;;
esac
