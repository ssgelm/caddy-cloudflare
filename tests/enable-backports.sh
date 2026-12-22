#!/bin/sh
# Run only in a disposable Debian Trixie CI container.
set -eu
cat > /etc/apt/sources.list.d/trixie-backports.sources <<'SOURCES'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SOURCES
