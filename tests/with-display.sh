#!/usr/bin/env bash
# Start a headless display server and run the suite under it.
#   with-display.sh x11       Xvfb + xclip/xsel
#   with-display.sh wayland   headless sway + wl-copy
#
# Used by both run-in-container.sh and CI so there is one setup to keep correct.

set -uo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

case "${1:-}" in
  x11)
    # The display server's own output must not land on our stdout: it outlives
    # the suite, and a caller reading us through a pipe would block on EOF.
    # This is precisely what xvfb-run gets wrong, so we start Xvfb ourselves.
    Xvfb :99 -screen 0 1024x768x24 >/tmp/xvfb.log 2>&1 &
    server_pid=$!
    sleep 2
    env -u WAYLAND_DISPLAY DISPLAY=:99 "$DIR/run-tests.sh"
    rc=$?
    ;;

  wayland)
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg}"
    mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
    # wl-clipboard needs a compositor that advertises a seat. Headless Weston
    # does not; wlroots (sway) does, with libseat stubbed out for containers.
    export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 LIBSEAT_BACKEND=noop
    sway -c /dev/null >/tmp/sway.log 2>&1 &
    server_pid=$!
    sleep 6
    sock=$(ls "$XDG_RUNTIME_DIR" 2>/dev/null | grep -m1 '^wayland-[0-9]*$')
    if [ -z "$sock" ]; then
      echo "with-display.sh: sway did not come up" >&2
      tail -15 /tmp/sway.log >&2
      exit 1
    fi
    env -u DISPLAY WAYLAND_DISPLAY="$sock" "$DIR/run-tests.sh"
    rc=$?
    ;;

  *)
    echo "usage: with-display.sh x11|wayland" >&2
    exit 2
    ;;
esac

kill "$server_pid" 2>/dev/null
exit "$rc"
