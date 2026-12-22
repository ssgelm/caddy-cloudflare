#!/bin/sh
set -eu

# Convert Go prerelease/pseudo-version separators to Debian's prerelease separator.
# A new upstream version sorts above previous packaging revisions.
caddy=$(go list -mod=readonly -m -f '{{.Version}}' github.com/caddyserver/caddy/v2)
cloudflare=$(go list -mod=readonly -m -f '{{.Version}}' github.com/caddy-dns/cloudflare)
revision=$(cat packaging/revision)
case "$revision" in
    ''|*[!0-9]*) echo "Invalid Debian revision: $revision" >&2; exit 1 ;;
esac
printf '%s+cloudflare%s-%s\n' "$(printf '%s' "${caddy#v}" | tr '-' '~')" \
    "$(printf '%s' "${cloudflare#v}" | tr '-' '~')" "$revision"
