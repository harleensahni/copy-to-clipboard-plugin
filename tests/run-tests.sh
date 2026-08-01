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
COPY_SH="$TESTS_DIR/../skills/copy-to-clipboard/scripts/copy.sh"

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

# A PATH with only the coreutils copy.sh needs — no clipboard tools.
make_env() {
  local dir tool real
  dir=$(mktemp -d)
  for tool in uname grep cat base64 tr sed bash mktemp rm; do
    real=$(command -v "$tool" 2>/dev/null) || continue
    ln -sf "$real" "$dir/$tool"
  done
  printf '%s\n' "$dir"
}

stub() { # dir name — a no-op stand-in that just has to exist and be executable
  rm -f "$1/$2"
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
    PATH="$dir" PROC_VERSION_FILE=/dev/null "$@" \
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
  PATH="$d" PROC_VERSION_FILE=/dev/null "$BASH" "$COPY_SH" </dev/null 2>&1 >/dev/null)
case "$err" in
  *wl-clipboard*xclip*) check "no-backend error names install packages" "yes" "yes" ;;
  *) check "no-backend error names install packages" "yes" "missing: $err" ;;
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
    PATH="$d" PROC_VERSION_FILE=/dev/null DISPLAY=:0 "$BASH" "$COPY_SH" 2>&1)
  check "forking backend releases the caller's pipe" "0" "$?"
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

if command -v script >/dev/null 2>&1; then
  osc_payload='select 1 from dual'
  osc_file=$(mktemp)
  printf '%s' "$osc_payload" > "$osc_file"
  osc_b64=$(printf '%s' "$osc_payload" | base64 | tr -d '\r\n')

  out=$(pty_run "CLIPBOARD_BACKEND=osc52 '$COPY_SH' < '$osc_file'")
  case "$out" in
    *"]52;c;$osc_b64"*) check "osc52 emits OSC 52 with correct base64" "yes" "yes" ;;
    *)                  check "osc52 emits OSC 52 with correct base64" "yes" "no (got: $(printf '%s' "$out" | tr -d '\033' | head -c 80))" ;;
  esac

  # Inside tmux the sequence must be wrapped in a DCS passthrough or tmux eats it.
  out=$(pty_run "TMUX=fake CLIPBOARD_BACKEND=osc52 '$COPY_SH' < '$osc_file'")
  case "$out" in
    *"Ptmux;"*"]52;c;$osc_b64"*) check "osc52 uses tmux DCS passthrough under TMUX" "yes" "yes" ;;
    *)                           check "osc52 uses tmux DCS passthrough under TMUX" "yes" "no" ;;
  esac

  rm -f "$osc_file"
else
  printf 'skip  osc52 emission tests (no script(1) to allocate a pty)\n'
fi

# With no terminal to write to, osc52 must fail loudly rather than claim success.
if [ ! -w /dev/tty ] 2>/dev/null; then
  printf 'x' | env CLIPBOARD_BACKEND=osc52 "$BASH" "$COPY_SH" >/dev/null 2>&1
  check "osc52 without a terminal exits 3" "3" "$?"
else
  printf 'skip  osc52 no-terminal test (this session has a usable /dev/tty)\n'
fi

echo "== real clipboard round-trip =="

payload="copy-to-clipboard round-trip $$"
backend=$("$BASH" "$COPY_SH" --print-backend 2>/dev/null)

case "$backend" in
  pbcopy)
    saved=$(pbpaste 2>/dev/null || true)
    printf '%s' "$payload" | "$BASH" "$COPY_SH"
    got=$(pbpaste)
    printf '%s' "$saved" | pbcopy   # leave the user's clipboard as we found it
    check "round-trip via pbcopy" "$payload" "$got"
    ;;
  xclip)
    printf '%s' "$payload" | "$BASH" "$COPY_SH"
    check "round-trip via xclip" "$payload" "$(xclip -o -selection clipboard)"
    ;;
  xsel)
    printf '%s' "$payload" | "$BASH" "$COPY_SH"
    check "round-trip via xsel" "$payload" "$(xsel --clipboard --output)"
    ;;
  wl-copy)
    printf '%s' "$payload" | "$BASH" "$COPY_SH"
    check "round-trip via wl-copy" "$payload" "$(wl-paste -n)"
    ;;
  clip.exe)
    printf '%s' "$payload" | "$BASH" "$COPY_SH"
    got=$(powershell.exe -NoProfile -Command Get-Clipboard | tr -d '\r\n')
    check "round-trip via clip.exe" "$payload" "$got"
    # The UTF-16LE conversion exists for exactly this case.
    unicode="café — naïve ✓"
    printf '%s' "$unicode" | "$BASH" "$COPY_SH"
    got=$(powershell.exe -NoProfile -Command Get-Clipboard | tr -d '\r\n')
    check "round-trip preserves non-ASCII via clip.exe" "$unicode" "$got"
    ;;
  *)
    printf 'skip  no real clipboard here (backend: %s)\n' "$backend"
    ;;
esac

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
