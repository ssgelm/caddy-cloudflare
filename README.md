# Caddy with Cloudflare DNS support for Debian

A Debian binary package for the standard Caddy distribution with the
[Cloudflare DNS module](https://github.com/caddy-dns/cloudflare), suitable for
ACME DNS-01 validation. No changes to the upstream Caddy source are required.

The package is built for Debian 13 (Trixie) on amd64 and arm64, and
requires `trixie-backports` for the distribution Caddy package.

## How it works

Install the caddy-cloudflare package alongside Debian's caddy package. A
package-owned dpkg diversion moves the distribution executable to
`/usr/bin/caddy.distrib` and installs the custom binary at `/usr/bin/caddy`.
Debian continues to own and update the service, service account, configuration
and support files. No service drop-in or alternatives are necessary.

The package depends on the same Caddy major/minor series as its custom
binary (for example, Caddy >= 2.11 and < 2.12). Patch releases need not
match. This keeps the distribution service and other files aligned with
the custom binary, while allowing updates within the series.

The custom package carries a Go module entry point with the standard Caddy
modules and the Cloudflare provider. The dependency versions and sums are
checked in so that automated dependency updates are reviewable.

## Install

Enable [Trixie backports](https://backports.debian.org/Instructions/)
if it is not already enabled. For example, create
`/etc/apt/sources.list.d/trixie-backports.sources` with:

```deb822
Types: deb
URIs: https://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
```

Run `sudo apt update`. Download the .deb for your architecture from the
project's GitHub Releases and verify it against SHA256SUMS. Install with
APT. Because backports are low priority by default, explicitly select the
backports Caddy package if APT does not resolve the versioned dependency
on its own; no global backports pin is necessary.

```sh
sudo apt install caddy/trixie-backports ./caddy-cloudflare_*_$(dpkg --print-architecture).deb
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

Build on Debian Trixie with backports enabled:

```sh
sudo apt install build-essential
sudo apt build-dep ./
dpkg-buildpackage -us -uc -b
```

The package uses standard Debian packaging and dh-golang. Trixie's version
of dh-golang supports opting into Go module mode. The build uses the
backported Go compiler and the pinned upstream module dependency graph,
rather than separately packaged Debian Go libraries. The configure step
fetches and verifies modules; subsequent build steps are offline.
This is a binary-package build for this repository, not a Debian archive
source package with all build dependencies available via APT.

The CI wrapper `packaging/build-deb.sh` additionally checks the changelog
version against the Go dependencies and copies the .deb to dist/. CI builds
in Debian Trixie containers natively on both architectures and tests package
installation (including backports dependency resolution), upgrade,
reinstall, conflicting diversion and removal paths.

Package versions combine the upstream Caddy and Cloudflare module versions
with the Debian revision in debian/changelog. When updating either
dependency, update debian/changelog to the version reported by
`packaging/version.sh`. Increment the Debian revision for packaging-only
releases, transitive dependency updates, or Go toolchain updates that change
the binary without changing either direct upstream version. Dependabot
proposes Go and workflow dependency updates for review.

Each successful architecture build uploads its .deb directly as an uncompressed
workflow artifact, which can be downloaded and installed without unzipping.
Every build validates the version, package name and architecture of the two
independent artifacts, produces SHA256SUMS, and scans the packaged executables
with govulncheck before uploading the release bundle. A tag equal to
`v$(packaging/version.sh)` publishes that validated bundle as a GitHub Release.

The release workflow then publishes the same two packages to
the configured Packagecloud repository for Debian Trixie, using
the Packagecloud REST API. The publishing job revalidates the bundle and
checks the SHA-256 digests before uploading. If a previous attempt already
uploaded a package with the same digest, the job skips it. A conflicting
package at the same version is an error; it is never overwritten or removed.
After both architectures are verified and indexed by Packagecloud, the
publishing job removes superseded versions of caddy-cloudflare for Debian
Trixie (amd64 and arm64 only). An older release cannot replace a newer one.
Other packages and GitHub Releases are left untouched; historical .deb
files remain downloadable from GitHub Releases for rollbacks.
Re-run the failed Packagecloud job to resume a partial upload or cleanup.
The account must have enough free storage for the old and new versions
to coexist briefly; Packagecloud measures peak storage over each billing
period.

To enable publishing, configure the GitHub Actions environment
`packagecloud` to allow only release tags matching `v*`, and set its
`PACKAGECLOUD_TOKEN` secret using a Packagecloud API token (not an APT
download token), and `PACKAGECLOUD_REPOSITORY` to the destination in
`owner/repository` format:

```sh
gh secret set PACKAGECLOUD_TOKEN --env packagecloud --repo ssgelm/caddy-cloudflare
gh secret set PACKAGECLOUD_REPOSITORY --env packagecloud --repo ssgelm/caddy-cloudflare
```

Ordinary CI and pull requests test publishing with a simulated API and do
not need the secret or contact Packagecloud. With the Packagecloud APT
repository and Trixie backports configured, install or upgrade through APT:

```sh
sudo apt update
sudo apt install caddy-cloudflare
```

If APT cannot resolve the versioned Caddy dependency automatically, select
`caddy/trixie-backports` explicitly.

## Vulnerability monitoring

CI scans the Go source when relevant dependencies or build inputs change and
weekly, using the same Debian Go toolchain and build configuration as the
package. On the weekly run (and on manual dispatch), it also downloads and
checks the binaries from the latest published stable release, if one exists.
This catches new advisories for already released packages even when main has
moved on.

The scanner version is pinned in `tests/govulncheck.sh`, but its vulnerability
database is updated independently. A scan fails if it finds an applicable
vulnerability with a known fixed version, or if the scanner itself fails.
Unfixed findings and module/package-only findings remain in the scan logs
without failing the check or generating warnings. Binary scans may be more
conservative than source scans, including for Debian's stripped executables
and backported Go security fixes.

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

The packaging code is Apache-2.0, matching the licenses of Caddy and
the Cloudflare module. Linked dependencies retain their respective
licenses. The binary package includes module and build information,
upstream license files, and the Debian Go compiler copyright file.
