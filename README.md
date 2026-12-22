# Caddy with Cloudflare DNS support for Debian

A Debian binary package for the standard Caddy distribution with the
[Cloudflare DNS module](https://github.com/caddy-dns/cloudflare), suitable for
ACME DNS-01 validation. No changes to the upstream Caddy source are required.

The package is built for Debian 13 (Trixie) on amd64 and arm64.

## How it works

Install the caddy-cloudflare package alongside Debian's caddy package. A
package-owned dpkg diversion moves the distribution executable to
`/usr/bin/caddy.distrib` and installs the custom binary at `/usr/bin/caddy`.
Debian continues to own and update the service, service account, configuration
and support files. No service drop-in or alternatives are necessary.

The custom package carries a Go module entry point with the standard Caddy
modules and the Cloudflare provider. The dependency versions and sums are
checked in so that automated dependency updates are reviewable.

## Install

Download the .deb for your architecture from the project's GitHub Releases
and verify it against SHA256SUMS. Install with APT, which resolves the
dependency on Debian's caddy package.

```sh
sudo apt install ./caddy-cloudflare_*_$(dpkg --print-architecture).deb
caddy version
caddy list-modules | grep -Fx dns.providers.cloudflare
```

Remove any existing local Caddy diversion or alternatives arrangement before
installing. The package refuses to overwrite an unrelated diversion.

Configure the [Cloudflare DNS module](https://github.com/caddy-dns/cloudflare)
using a scoped API token (Zone DNS Edit and Zone Read). Keep credentials
outside the Caddyfile and Git. If supplying secrets through the service
environment, ensure your Caddy invocation does not include `--environ`,
which can log environment variables.

## Build and release

On Linux with Go 1.26 and dpkg tooling:

```sh
packaging/build-deb.sh
```

The resulting packages are under dist/. CI builds natively for both
architectures and exercises the package's install, upgrade, reinstall,
conflicting diversion and removal paths in disposable Debian containers.

Package versions combine the upstream Caddy and Cloudflare module versions
with the packaging revision in packaging/revision. Increase that revision
when releasing a change that doesn't increase either direct module version.

Create a tag equal to `v$(packaging/version.sh)` to publish the two tested
packages and their checksums as a GitHub Release. Dependency updates and
workflow updates are proposed by Dependabot. Review both before publishing.

## Upgrades and removal

APT upgrades to caddy update the distribution's diverted executable and
support files. **They do not update the active custom binary.** Track upstream
Caddy and Cloudflare module releases and security fixes, build a new package,
and install that package. Do not use Caddy's self-upgrade command with these
packages.

On installation or upgrade the package asks systemd to restart an already
running Caddy service, respecting Debian's service policy. On removal the
distribution executable is restored without restarting the service. Remove
plugin-specific Caddyfile directives and check the configuration before
restarting stock Caddy.

## License

The packaging code is Apache-2.0. The linked Caddy and Cloudflare modules
and their dependencies have their own licenses. The binary package includes
module and build information, upstream license files, and the Go license.
