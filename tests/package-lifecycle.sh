#!/bin/sh
# Run inside a disposable Debian Trixie container as root. Never on a live host.
set -eu

package=$1
export DEBIAN_FRONTEND=noninteractive
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
/bin/sh /enable-backports.sh
apt-get update
# Try the automatic dependency resolution first. Depending on the APT
# resolver, backports' low priority may require an explicit suite selection.
if apt-get -s install --no-install-recommends "$package"; then
    apt-get install -y --no-install-recommends "$package"
else
    echo "Explicitly selecting Caddy from backports."
    apt-get install -y --no-install-recommends caddy/trixie-backports "$package"
fi

# Regardless of resolver behavior, the versioned dependency must select
# the backports package.
case "$(dpkg-query -W -f='${Version}' caddy)" in
    *~bpo13+*) ;;
    *) echo "Expected Caddy from trixie-backports" >&2; exit 1 ;;
esac

assert_custom() {
    test "$(dpkg-divert --listpackage /usr/bin/caddy)" = caddy-cloudflare
    test "$(dpkg-divert --truename /usr/bin/caddy)" = /usr/bin/caddy.distrib
    test -x /usr/bin/caddy.distrib
    caddy list-modules | grep -Fx dns.providers.cloudflare
    if /usr/bin/caddy.distrib list-modules | grep -Fx dns.providers.cloudflare; then
        echo "Expected an unmodified distribution Caddy." >&2
        exit 1
    fi
}
assert_stock() {
    test -z "$(dpkg-divert --listpackage /usr/bin/caddy)"
    test ! -e /usr/bin/caddy.distrib
    test -x /usr/bin/caddy
    sha256sum -c /tmp/stock-caddy.sha256
    if caddy list-modules | grep -Fx dns.providers.cloudflare; then
        echo "Expected restored distribution Caddy." >&2
        exit 1
    fi
}

assert_custom
sha256sum /usr/bin/caddy > /tmp/custom-caddy.sha256
sha256sum /usr/bin/caddy.distrib | sed 's|/usr/bin/caddy.distrib|/usr/bin/caddy|' > /tmp/stock-caddy.sha256

# Prove that a Cloudflare DNS-01 configuration provisions with the installed
# custom module. The synthetic token is never used to request a certificate.
cat > /tmp/Caddyfile <<'CADDY'
https://example.invalid {
    tls {
        dns cloudflare {env.CF_API_TOKEN}
    }
    respond "ok"
}
CADDY
CF_API_TOKEN=cfut_abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNO \
    caddy validate --adapter caddyfile --config /tmp/Caddyfile

# Reinstall the stock package: its executable must stay diverted.
apt-get install -y --reinstall caddy/trixie-backports
assert_custom
sha256sum -c /tmp/custom-caddy.sha256
sha256sum /usr/bin/caddy.distrib | sed 's|/usr/bin/caddy.distrib|/usr/bin/caddy|' > /tmp/stock-caddy.sha256

# Simulate a new packaging revision and upgrade without touching the diversion.
dpkg-deb -R "$package" /tmp/upgrade
version=$(dpkg-deb -f "$package" Version)
sed -i "s/^Version:.*/Version: $version+test1/" /tmp/upgrade/DEBIAN/control
dpkg-deb --root-owner-group -b /tmp/upgrade /tmp/upgrade.deb
dpkg -i /tmp/upgrade.deb
assert_custom
sha256sum -c /tmp/custom-caddy.sha256

dpkg -r caddy-cloudflare
assert_stock
dpkg -i "$package"
assert_custom
dpkg --purge caddy-cloudflare
assert_stock

# Another administrator's local diversion must not be overwritten.
dpkg-divert --local --rename --add --divert /usr/bin/caddy.local /usr/bin/caddy
if dpkg -i "$package"; then
    echo "Unexpected success with a conflicting diversion" >&2
    exit 1
fi
test "$(dpkg-divert --listpackage /usr/bin/caddy)" = LOCAL
test -x /usr/bin/caddy.local
dpkg-divert --local --rename --remove --divert /usr/bin/caddy.local /usr/bin/caddy
assert_stock
echo "Package lifecycle checks passed."
