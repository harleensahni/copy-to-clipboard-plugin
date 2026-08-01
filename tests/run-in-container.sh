#!/usr/bin/env bash
# Run the Linux half of the suite locally, against real X11 and Wayland servers,
# without needing a Linux machine. Works with podman or docker.

set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$DIR/.." && pwd)
ENGINE=${CONTAINER_ENGINE:-$(command -v podman || command -v docker)}

if [ -z "${ENGINE:-}" ]; then
  echo "run-in-container.sh: need podman or docker on PATH" >&2
  exit 1
fi

echo "building image with $(basename "$ENGINE")..."
"$ENGINE" build -q -t clipboard-test -f "$DIR/Containerfile" "$DIR" >/dev/null

status=0
for stack in x11 wayland; do
  echo
  echo "===== $stack ====="
  "$ENGINE" run --rm -v "$ROOT:/plugin:ro" clipboard-test \
    -c "/plugin/tests/with-display.sh $stack" || status=1
done

exit "$status"
