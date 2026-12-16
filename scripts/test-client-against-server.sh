#!/bin/sh
# End-to-end check: builds and starts the books server in a throwaway container over a library folder
# (mounted read-only), creates a test user in a temporary database, and runs the app's live client
# test against it. Nothing is published on the host network; everything is removed afterwards.
#   scripts/test-client-against-server.sh /path/to/books
set -eu
cd "$(dirname "$0")/.."
LIBRARY=${1:?usage: $0 /path/to/books}
NAME=bookflow-e2e-$$
DATA=$(mktemp -d)
trap 'docker rm -f "$NAME" >/dev/null 2>&1; docker network rm "$NAME" >/dev/null 2>&1; rm -rf "$DATA"' EXIT

docker network create "$NAME" >/dev/null
scripts/server-swift.sh build -q
run_server() {
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD":/src -v bookflow-server-swiftpm:/build \
    -v "$LIBRARY":/books:ro -v "$DATA":/data -e BOOKS_DATA=/data -e BOOKS_LIBRARIES="Books=/books" "$@"
}
run_server -e BOOKS_PASSWORD=e2e-password swift:6.4.3-noble /build/debug/books-server add-user e2e >/dev/null
run_server -d --name "$NAME" --network "$NAME" swift:6.4.3-noble /build/debug/books-server >/dev/null
sleep 4
docker run --rm -v "$PWD":/src:ro -v bookflow-swiftpm:/build -w /src --network "$NAME" \
  -e BOOKFLOW_SERVER_URL="http://$NAME:7080" -e BOOKFLOW_SERVER_USER=e2e -e BOOKFLOW_SERVER_PASSWORD=e2e-password \
  swift:6.4.3-noble swift test --package-path ios --scratch-path /build --filter BooksServerLiveTests
