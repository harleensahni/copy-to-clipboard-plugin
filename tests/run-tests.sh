#!/usr/bin/env bash
# Test suite for scripts/copy.sh.
#
# Detection tests are hermetic: each builds a throwaway PATH containing only
# the tools that platform would have, so the host's real clipboard tools can't
# leak in. The round-trip test at the end is the opposite — it exercises the
# real clipboard of whatever machine this runs on, which is why CI runs it on
# Linux, macOS and Windows.

set -uo pipefail

TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
COPY_SH="$TESTS_DIR/../skills/copy/scripts/copy.sh"

pass=0
fail=0

check() { # label expected actual
  if [ "$2" = "$3" ]; then
    printf 'ok    %s\n' "$1"
    pass=$((pass + 1))
  else
    printf 'FAIL  %s\n        expected: %s\n        actual:   %s\n' "$1" "$2" "$3"
    fail=$((fail + 1))
  fi
}

# Windows needs its real coreutils directory kept on the stub PATH: the MSYS
# binaries link against msys-2.0.dll, and once isolated in a temp dir they fail
# to start and silently produce no output — which reads exactly like a tool
# working but returning nothing. That directory holds no clipboard tools
# (clip.exe lives in System32), so detection stays hermetic either way.
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) BASE_PATH=$(dirname "$(command -v cat)") ;;
  *)                    BASE_PATH="" ;;
esac

env_path() { printf '%s' "$1${BASE_PATH:+:$BASE_PATH}"; }

# A PATH with only the coreutils copy.sh needs — no clipboard tools.
make_env() {
  local dir tool real
  dir=$(mktemp -d)
  if [ -z "$BASE_PATH" ]; then
    for tool in uname grep cat base64 tr sed bash mktemp rm; do
      real=$(command -v "$tool" 2>/dev/null) || continue
      ln -sf "$real" "$dir/$tool"
    done
  fi
  printf '%s\n' "$dir"
}

# Captured before any PATH narrowing, so the real binary is still findable.
REAL_CLIP=$(command -v clip.exe 2>/dev/null || true)

stub() { # dir name — a no-op stand-in that just has to exist and be executable
  rm -f "$1/$2"
  # Windows won't execute a .exe that isn't a real PE image, so a shell script
  # named clip.exe is invisible to command -v there. Detection tests only print
  # the chosen backend and never run it, so borrowing the real binary is safe.
  if [ "$2" = "clip.exe" ] && [ -n "$REAL_CLIP" ]; then
    case "$(uname -s)" in
      MINGW*|MSYS*|CYGWIN*) cp "$REAL_CLIP" "$1/$2"; return 0 ;;
    esac
  fi
  printf '#!/bin/sh\nexit 0\n' > "$1/$2"
  chmod +x "$1/$2"
}

fake_uname() { # dir value
  # Must unlink first: make_env symlinked the real uname here, and a plain
  # redirect would follow the symlink and try to write to /usr/bin/uname.
  rm -f "$1/uname"
  cat > "$1/uname" <<EOF
#!/bin/sh
echo "$2"
EOF
  chmod +x "$1/uname"
}

wsl_proc_file() {
  local f
  f=$(mktemp)
  echo 'Linux version 5.15.90.1-microsoft-standard-WSL2' > "$f"
  printf '%s\n' "$f"
}

detect() { # dir [VAR=val ...]
  local dir=$1
  shift
  env -u DISPLAY -u WAYLAND_DISPLAY -u CLIPBOARD_BACKEND -u TMUX \
    PATH="$(env_path "$dir")" PROC_VERSION_FILE=/dev/null "$@" \
    "$BASH" "$COPY_SH" --print-backend 2>/dev/null
}

echo "== detection =="

d=$(make_env); fake_uname "$d" Darwin
check "macOS selects pbcopy" "pbcopy" "$(detect "$d")"

d=$(make_env); fake_uname "$d" "MINGW64_NT-10.0-22631"; stub "$d" clip.exe
check "Git Bash on Windows selects clip.exe" "clip.exe" "$(detect "$d")"

d=$(make_env); fake_uname "$d" Linux; stub "$d" clip.exe
check "WSL selects clip.exe" "clip.exe" "$(detect "$d" PROC_VERSION_FILE="$(wsl_proc_file)")"

# WSLg exports both display vars; the Windows clipboard must still win.
d=$(make_env); fake_uname "$d" Linux; stub "$d" clip.exe; stub "$d" wl-copy; stub "$d" xclip
check "WSL beats WSLg display vars" "clip.exe" \
  "$(detect "$d" PROC_VERSION_FILE="$(wsl_proc_file)" WAYLAND_DISPLAY=wayland-0 DISPLAY=:0)"

d=$(make_env); fake_uname "$d" Linux; stub "$d" xclip
check "WSL without interop falls through to X11" "xclip" \
  "$(detect "$d" PROC_VERSION_FILE="$(wsl_proc_file)" DISPLAY=:0)"

d=$(make_env); fake_uname "$d" Linux; stub "$d" wl-copy; stub "$d" xclip
check "Wayland preferred over X11" "wl-copy" \
  "$(detect "$d" WAYLAND_DISPLAY=wayland-0 DISPLAY=:0)"

d=$(make_env); fake_uname "$d" Linux; stub "$d" xclip
check "Wayland session without wl-copy falls back to X11" "xclip" \
  "$(detect "$d" WAYLAND_DISPLAY=wayland-0 DISPLAY=:0)"

d=$(make_env); fake_uname "$d" Linux; stub "$d" xclip; stub "$d" xsel
check "X11 prefers xclip" "xclip" "$(detect "$d" DISPLAY=:0)"

d=$(make_env); fake_uname "$d" Linux; stub "$d" xsel
check "X11 falls back to xsel" "xsel" "$(detect "$d" DISPLAY=:0)"

d=$(make_env); fake_uname "$d" Linux
check "headless Linux reports none" "none" "$(detect "$d")"

d=$(make_env); fake_uname "$d" Darwin
check "CLIPBOARD_BACKEND overrides detection" "osc52" "$(detect "$d" CLIPBOARD_BACKEND=osc52)"

echo "== failure mode =="

d=$(make_env); fake_uname "$d" Linux
detect "$d" >/dev/null 2>&1
check "no backend exits 3" "3" "$?"

d=$(make_env); fake_uname "$d" Linux
err=$(env -u DISPLAY -u WAYLAND_DISPLAY -u CLIPBOARD_BACKEND \
  PATH="$(env_path "$d")" PROC_VERSION_FILE=/dev/null "$BASH" "$COPY_SH" </dev/null 2>&1 >/dev/null)
err_rc=$?
case "$err" in
  *wl-clipboard*xclip*) check "no-backend error names install packages" "yes" "yes" ;;
  *) check "no-backend error names install packages" "yes" \
       "no (rc=$err_rc stderr=[$(printf '%s' "$err" | cat -v | tr '\n' '|' | head -c 200)] tools=[$(ls "$d" | tr '\n' ' ')])" ;;
esac

echo "== forking backends must not hold the caller's pipe =="

# Real xclip/xsel/wl-copy fork a daemon to keep owning the selection. If that
# child keeps our stdout, a caller reading through a pipe hangs forever — which
# is exactly how Claude Code's Bash tool invokes this. The command substitution
# below waits for EOF, so it reproduces the hang precisely.
d=$(make_env); fake_uname "$d" Linux
cat > "$d/xclip" <<'STUB'
#!/bin/sh
cat >/dev/null
sleep 30 &          # daemonize, inheriting whatever fds we were handed
exit 0
STUB
chmod +x "$d/xclip"

# base macOS has no timeout(1); without a bound a regression would hang the suite.
timeout_bin=$(command -v timeout || command -v gtimeout || true)
if [ -n "$timeout_bin" ]; then
  out=$(printf 'payload' | "$timeout_bin" 10 env -u WAYLAND_DISPLAY -u CLIPBOARD_BACKEND \
    PATH="$(env_path "$d")" PROC_VERSION_FILE=/dev/null DISPLAY=:0 "$BASH" "$COPY_SH" 2>&1)
  fork_rc=$?
  if [ "$fork_rc" = 0 ]; then
    check "forking backend releases the caller's pipe" "0" "0"
  else
    check "forking backend releases the caller's pipe" "0" \
      "$fork_rc (out=[$(printf '%s' "$out" | cat -v | tr '\n' '|' | head -c 200)] tools=[$(ls "$d" | tr '\n' ' ')])"
  fi
else
  printf 'skip  forking-backend test (no timeout(1) on this host)\n'
fi

echo "== osc52 (remote / SSH sessions) =="

# OSC 52 hands the text to the terminal emulator over an escape sequence, so
# the thing to verify is the bytes on the wire. script(1) gives us a pty to
# capture them from; the payload is read from a file so terminal echo of stdin
# can't pollute what we capture.
pty_run() { # command-string -> whatever the command wrote to the pty
  case "$(uname -s)" in
    Darwin) script -q /dev/null "$BASH" -c "$1" 2>/dev/null ;;
    *)      script -q -c "$BASH -c \"$1\"" /dev/null 2>/dev/null ;;
  esac
}

pty_works() {
  case "$(pty_run "printf pty-ok" 2>/dev/null)" in *pty-ok*) return 0 ;; esac
  return 1
}

# script(1) can intermittently fail to get a pty — no controlling terminal, or
# pty exhaustion under load. That is an environment limit, not a copy.sh bug, so
# probe once and skip instead of emitting three misleading failures.
if command -v script >/dev/null 2>&1 && pty_works; then
  osc_payload='select 1 from dual'
  osc_file=$(mktemp)
  printf '%s' "$osc_payload" > "$osc_file"
  osc_b64=$(printf '%s' "$osc_payload" | base64 | tr -d '\r\n')

  out=$(pty_run "CLIPBOARD_BACKEND=osc52 '$COPY_SH' < '$osc_file'")
  case "$out" in
    *"]52;c;$osc_b64"*) check "osc52 emits OSC 52 with correct base64" "yes" "yes" ;;
    *)                  check "osc52 emits OSC 52 with correct base64" "yes" "no (got: $(printf '%s' "$out" | tr -d '\033' | head -c 80))" ;;
  esac

  # OSC 52 carries base64 of the raw UTF-8 bytes, so non-ASCII must survive too.
  uni_payload='café — naïve ✓ 日本語 🎉'
  printf '%s' "$uni_payload" > "$osc_file"
  uni_b64=$(printf '%s' "$uni_payload" | base64 | tr -d '\r\n')
  out=$(pty_run "CLIPBOARD_BACKEND=osc52 '$COPY_SH' < '$osc_file'")
  case "$out" in
    *"]52;c;$uni_b64"*) check "osc52 preserves non-ASCII" "yes" "yes" ;;
    *)                  check "osc52 preserves non-ASCII" "yes" "no" ;;
  esac
  printf '%s' "$osc_payload" > "$osc_file"

  # Inside tmux the sequence must be wrapped in a DCS passthrough or tmux eats it.
  out=$(pty_run "TMUX=fake CLIPBOARD_BACKEND=osc52 '$COPY_SH' < '$osc_file'")
  case "$out" in
    *"Ptmux;"*"]52;c;$osc_b64"*) check "osc52 uses tmux DCS passthrough under TMUX" "yes" "yes" ;;
    *)                           check "osc52 uses tmux DCS passthrough under TMUX" "yes" "no" ;;
  esac

  rm -f "$osc_file"
else
  printf 'skip  osc52 emission tests (no usable pty from script(1) here)\n'
fi

# With no terminal to write to, osc52 must fail loudly rather than claim success.
if [ ! -w /dev/tty ] 2>/dev/null; then
  printf 'x' | env CLIPBOARD_BACKEND=osc52 "$BASH" "$COPY_SH" >/dev/null 2>&1
  check "osc52 without a terminal exits 3" "3" "$?"
else
  printf 'skip  osc52 no-terminal test (this session has a usable /dev/tty)\n'
fi

echo "== real clipboard round-trip =="

backend=$("$BASH" "$COPY_SH" --print-backend 2>/dev/null)

read_clipboard() {
  case "$backend" in
    pbcopy)   pbpaste ;;
    xclip)    xclip -o -selection clipboard ;;
    xsel)     xsel --clipboard --output ;;
    wl-copy)  wl-paste -n ;;
    clip.exe) powershell.exe -NoProfile -Command Get-Clipboard | tr -d '\r\n' ;;
  esac
}

case "$backend" in
  pbcopy|xclip|xsel|wl-copy|clip.exe)
    # macOS: put the user's clipboard back when we're done with it.
    saved=""
    [ "$backend" = pbcopy ] && saved=$(pbpaste 2>/dev/null || true)

    # Every backend gets an ASCII payload and a non-ASCII one. The second is
    # why clip.exe converts to UTF-16LE, and it stops an encoding assumption
    # from creeping into any of the others unnoticed.
    for payload in "ascii round-trip $$" "café — naïve ✓ 日本語 🎉"; do
      case "$payload" in
        ascii*) label="round-trip via $backend" ;;
        *)      label="round-trip preserves non-ASCII via $backend" ;;
      esac
      printf '%s' "$payload" | "$BASH" "$COPY_SH"
      check "$label" "$payload" "$(read_clipboard)"
    done

    [ -n "$saved" ] && printf '%s' "$saved" | pbcopy
    ;;
  *)
    printf 'skip  no real clipboard here (backend: %s)\n' "$backend"
    ;;
esac

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
