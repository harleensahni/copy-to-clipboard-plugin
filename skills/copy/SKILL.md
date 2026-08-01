---
name: copy
description: >-
  Clipboard helper for macOS, Linux and Windows. Two modes — (a) proactive:
  when your next response
  includes text the user will need to paste somewhere external (a query for
  Grafana, a shell command, a config snippet, JavaScript for the browser
  console), show it inline as usual AND ask
  via AskUserQuestion if they want it copied to clipboard; (b) user-invoked:
  when the user types `/clipboard:copy [optional target]`, skip the
  confirmation and copy immediately (best-effort selection from the previous
  response, or the target the user named).
---

# Copy to clipboard

## Two modes

### Mode A — proactive (skill auto-applied while constructing a response)

Trigger: your response is about to include text the user will need to paste somewhere external. Examples:
- A PromQL / LogQL / SQL query for Grafana Explore
- A shell command they should run themselves (NOT via the Bash tool)
- A config snippet for a file they edit by hand
- A JavaScript snippet they'll paste into the browser devtools console
- A long URL or a curl invocation carrying credentials

Action:
1. Show the text inline first — code-fenced as usual — so they can read it before deciding.
2. After the response body, use `AskUserQuestion` with one short question:
   > "Copy *\<one-line description\>* to clipboard?"
   Options: `Yes` / `No thanks`. Single-select. No multiSelect, no preview.
3. On `Yes`, run via Bash (quoted heredoc — keeps `$variables` and `` `backticks` `` from shell-expanding):
   ```bash
   cat <<'PBCOPY_EOF' | "${CLAUDE_SKILL_DIR}/scripts/copy.sh"
   <verbatim content>
   PBCOPY_EOF
   ```
4. Confirm afterwards in one short line: `Copied.` If the helper exited non-zero it
   printed an install hint on stderr — relay that instead of claiming success.
5. On `No`, do nothing further. Don't re-ask this turn.

If a response has multiple distinct copyable blocks, batch into ONE AskUserQuestion: `Copy A` / `Copy B` / `Copy both` / `Copy none` — not one prompt per block.

### Mode B — user-invoked (the user typed `/clipboard:copy ...`)

Trigger: you see a `<command-name>copy</command-name>` tag in the current turn, OR the user's message text starts with `/clipboard:copy`. Args (the text after the command name) name a specific target; absence of args means "best-effort from the previous response."

Action — SKIP the confirmation. Copy immediately:

- **No args** (`/clipboard:copy`): pick the most recent block in your previous response that was a copy candidate (code-fenced PromQL / shell command / config snippet / etc.). If multiple, pick the largest / most prominent block.
- **Args** (e.g. `/clipboard:copy the sql query` or `/clipboard:copy the PromQL`): find the block in recent context (this turn or the last few responses) that matches the description and copy that one.
- **Ambiguous match** (the description fits multiple blocks): copy the most recent one and mention in the confirmation line which one you picked, so they can re-issue if you guessed wrong.
- **No matching block found**: tell the user briefly that there's nothing matching to copy. Don't fabricate.

Then run the same `copy.sh` heredoc as Mode A. Confirm with one line:
> `Copied: <one-line summary of what's now on the clipboard>.`

## Skip cases (both modes)

Never copy:
- Code in a diff / commit (lives in the file, not the clipboard)
- file:line citations — already clickable in the terminal
- The chat response itself (just write it normally)
- Secrets the user didn't explicitly ask for as copyable (tokens, passwords, API keys, .env contents) — unless they explicitly invoked Mode B with args naming the secret

## Bypass for proactive mode

If the user's message contains "don't copy that" / "just show it" / similar, skip the question for that response. They can still invoke Mode B explicitly if they change their mind.

## Platform

`scripts/copy.sh` does the platform detection — don't call `pbcopy` (or any other
clipboard command) directly. It selects: `pbcopy` on macOS, `clip.exe` under WSL
and Git Bash, `wl-copy` on Wayland, `xclip` or `xsel` on X11.

macOS and Windows always have their clipboard tool preinstalled. **Linux often
does not** — `xclip` / `wl-clipboard` usually need installing. When nothing is
available the helper exits 3 and prints the install command for the user's
distro; surface that message rather than reporting a successful copy.

**Windows without Git for Windows** has no bash at all — Claude Code falls back to
a PowerShell tool there. In that case skip the script and copy with:

```powershell
Set-Clipboard -Value @'
<verbatim content>
'@
```

**Remote sessions** (SSH'd into a machine with no clipboard of its own): rerun as
`CLIPBOARD_BACKEND=osc52 "${CLAUDE_SKILL_DIR}/scripts/copy.sh"`, which hands the
text to the user's terminal emulator instead. Only offer this after the normal
path has failed — it depends on terminal support (iTerm2, kitty, WezTerm, Windows
Terminal; not Apple's Terminal.app) and success can't be verified.
