#!/bin/sh
# Runs the BookflowCore tests in the official Swift container, for machines
# without Xcode. Cover-image tests need ImageIO and run only on Apple platforms.
set -eu
cd "$(dirname "$0")/.."
exec docker run --rm -v "$PWD":/src:ro -v bookflow-swiftpm:/build -w /src \
  swift:6.4.3-noble swift test --package-path ios --scratch-path /build "$@"
