#!/usr/bin/env bash
# Copy stdin to the system clipboard.
#
# Detection order: pbcopy (macOS), clip.exe (WSL, Git Bash), wl-copy (Wayland),
# xclip then xsel (X11). Set CLIPBOARD_BACKEND to force one, including osc52
# for remote sessions where the machine running this has no clipboard of its own.
#
# Exit 0 on success, 3 when no backend is available (install hint on stderr).

set -uo pipefail

# Overridable so the test suite can simulate a WSL kernel banner.
PROC_VERSION_FILE="${PROC_VERSION_FILE:-/proc/version}"

have() { command -v "$1" >/dev/null 2>&1; }

detect_backend() {
  if [ -n "${CLIPBOARD_BACKEND:-}" ]; then
    printf '%s\n' "$CLIPBOARD_BACKEND"
    return 0
  fi

  case "$(uname -s 2>/dev/null || echo unknown)" in
    Darwin)               printf 'pbcopy\n';   return 0 ;;
    MINGW*|MSYS*|CYGWIN*) printf 'clip.exe\n'; return 0 ;;
  esac

  # WSL wants the Windows clipboard even though WSLg also exports
  # WAYLAND_DISPLAY and DISPLAY — the desktop the user sees is Windows.
  # Falls through if interop is off and clip.exe isn't reachable.
  if grep -qiE 'microsoft|wsl' "$PROC_VERSION_FILE" 2>/dev/null && have clip.exe; then
    printf 'clip.exe\n'
    return 0
  fi

  # Wayland before X11: a Wayland session usually sets DISPLAY too, for Xwayland.
  if [ -n "${WAYLAND_DISPLAY:-}" ] && have wl-copy; then
    printf 'wl-copy\n'
    return 0
  fi

  if [ -n "${DISPLAY:-}" ]; then
    if have xclip; then printf 'xclip\n'; return 0; fi
    if have xsel;  then printf 'xsel\n';  return 0; fi
  fi

  printf 'none\n'
  return 0
}

emit_osc52() {
  local payload
  # No -w0: macOS base64 doesn't have it, so strip wrapping after the fact.
  payload=$(base64 | tr -d '\r\n')
  if [ ! -w /dev/tty ]; then
    echo "copy.sh: osc52 needs a terminal, but /dev/tty is not writable" >&2
    return 3
  fi
  if [ -n "${TMUX:-}" ]; then
    printf '\033Ptmux;\033\033]52;c;%s\007\033\\' "$payload" > /dev/tty
  else
    printf '\033]52;c;%s\007' "$payload" > /dev/tty
  fi
}

no_backend_error() {
  cat >&2 <<'EOF'
copy.sh: no clipboard backend found.

  Debian/Ubuntu   sudo apt install wl-clipboard   # Wayland
                  sudo apt install xclip          # X11
  Fedora/RHEL     sudo dnf install wl-clipboard   # Wayland
                  sudo dnf install xclip          # X11
  Arch            sudo pacman -S wl-clipboard     # or xclip

Over SSH with no local clipboard, set CLIPBOARD_BACKEND=osc52 — it hands the
text to your terminal emulator instead. Needs a terminal that supports OSC 52
(iTerm2, kitty, WezTerm, Windows Terminal; not Apple's Terminal.app).
EOF
  return 3
}

# X11 and Wayland clipboard tools fork a daemon that keeps owning the selection
# after we exit, and that child inherits our stdout/stderr. When the caller is
# reading us through a pipe it will block on EOF for as long as the daemon
# lives — so give the daemon a file to hold instead, and replay stderr.
run_detached() {
  local err status
  err=$(mktemp)
  "$@" >/dev/null 2>"$err"
  status=$?
  [ -s "$err" ] && cat "$err" >&2
  rm -f "$err"
  return "$status"
}

copy_with() {
  case "$1" in
    pbcopy)   pbcopy ;;
    wl-copy)  run_detached wl-copy ;;
    xclip)    run_detached xclip -selection clipboard ;;
    xsel)     run_detached xsel --clipboard --input ;;
    # clip.exe decodes stdin using the console codepage, which mangles
    # non-ASCII UTF-8. UTF-16LE is what it actually wants.
    clip.exe) if have iconv; then iconv -f UTF-8 -t UTF-16LE | clip.exe; else clip.exe; fi ;;
    osc52)    emit_osc52 ;;
    none)     no_backend_error ;;
    *)        echo "copy.sh: unknown backend '$1'" >&2; return 2 ;;
  esac
}

main() {
  local backend
  backend=$(detect_backend)

  if [ "${1:-}" = "--print-backend" ]; then
    printf '%s\n' "$backend"
    [ "$backend" = "none" ] && return 3
    return 0
  fi

  copy_with "$backend"
}

main "$@"
