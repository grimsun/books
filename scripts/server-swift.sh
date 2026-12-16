#!/bin/sh
# Runs a swift command for the server package in the official Swift container, as the calling user,
# e.g. `scripts/server-swift.sh test` or `scripts/server-swift.sh build -c release`.
set -eu
cd "$(dirname "$0")/.."
exec docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD":/src -v bookflow-server-swiftpm:/build \
  -w /src/server swift:6.4.3-noble swift "$@" --scratch-path /build
