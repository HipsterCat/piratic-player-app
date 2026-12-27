#!/bin/bash
# Tests of the logic modules (Packages/Piratic without UI) on Linux: no Mac, no simulator.
#   tools/linux-tests.sh                      every module
#   tools/linux-tests.sh --filter CoreModels  what `swift test` takes
# Uses the machine's own Swift, or the official image through Docker (Claude's cloud
# container has Docker installed but not running: it is started here).
set -euo pipefail
cd "$(dirname "$0")/.."
image="${SWIFT_IMAGE:-swift:6.3-noble}"
build="${PIRATIC_LINUX_BUILD:-$HOME/.cache/piratic-linux-build}"
mkdir -p "$build"
build="$(cd "$build" && pwd)"  # Docker takes a relative path for a volume's name.
if [ "$(uname)" = Linux ] && command -v swift >/dev/null; then
  exec swift test --package-path Packages/Piratic --scratch-path "$build" "$@"
fi

if ! docker info >/dev/null 2>&1 && [ "$(uname)" = Linux ] && [ "$(id -u)" = 0 ]; then
  nohup dockerd >/tmp/dockerd.log 2>&1 &
  for _ in $(seq 20); do docker info >/dev/null 2>&1 && break; sleep 1; done
fi
options=(--rm -v "$PWD:/repo" -v "$build:/build" -w /repo)
# Behind a proxy with its own certificate authority, as in the cloud container.
if [ -n "${HTTPS_PROXY:-}" ]; then options+=(--network host -e HTTPS_PROXY); fi
if [ -f "${SSL_CERT_FILE:-}" ]; then
  options+=(-v "$SSL_CERT_FILE:/ca.crt:ro" -e SSL_CERT_FILE=/ca.crt -e GIT_SSL_CAINFO=/ca.crt)
fi
exec docker run "${options[@]}" "$image" \
  swift test --package-path Packages/Piratic --scratch-path /build "$@"
