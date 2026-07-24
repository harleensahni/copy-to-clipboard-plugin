---
name: copy-to-clipboard
description: >-
  macOS pbcopy helper. Two modes — (a) proactive: when your next response
  includes text the user will need to paste somewhere external (a query for
  Grafana, a shell command, a config snippet), show it inline as usual AND ask
  via AskUserQuestion if they want it copied to clipboard; (b) user-invoked:
  when the user types `/copy-to-clipboard [optional target]`, skip the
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
- A long URL or a curl invocation carrying credentials

Action:
1. Show the text inline first — code-fenced as usual — so they can read it before deciding.
2. After the response body, use `AskUserQuestion` with one short question:
   > "Copy *\<one-line description\>* to clipboard?"
   Options: `Yes` / `No thanks`. Single-select. No multiSelect, no preview.
3. On `Yes`, run via Bash (quoted heredoc — keeps `$variables` and `` `backticks` `` from shell-expanding):
   ```bash
   cat <<'PBCOPY_EOF' | pbcopy
   <verbatim content>
   PBCOPY_EOF
   ```
4. Confirm afterwards in one short line: `Copied.`
5. On `No`, do nothing further. Don't re-ask this turn.

If a response has multiple distinct copyable blocks, batch into ONE AskUserQuestion: `Copy A` / `Copy B` / `Copy both` / `Copy none` — not one prompt per block.

### Mode B — user-invoked (the user typed `/copy-to-clipboard ...`)

Trigger: you see a `<command-name>copy-to-clipboard</command-name>` tag in the current turn, OR the user's message text starts with `/copy-to-clipboard`. Args (the text after the command name) name a specific target; absence of args means "best-effort from the previous response."

Action — SKIP the confirmation. Copy immediately:

- **No args** (`/copy-to-clipboard`): pick the most recent block in your previous response that was a copy candidate (code-fenced PromQL / shell command / config snippet / etc.). If multiple, pick the largest / most prominent block.
- **Args** (e.g. `/copy-to-clipboard the sql query` or `/copy-to-clipboard the PromQL`): find the block in recent context (this turn or the last few responses) that matches the description and copy that one.
- **Ambiguous match** (the description fits multiple blocks): copy the most recent one and mention in the confirmation line which one you picked, so they can re-issue if you guessed wrong.
- **No matching block found**: tell the user briefly that there's nothing matching to copy. Don't fabricate.

Then run the same pbcopy heredoc as Mode A. Confirm with one line:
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

macOS only. `pbcopy` is in `/usr/bin/pbcopy` on every macOS install — no PATH guard needed. Linux/Windows extension (xclip / wl-copy / clip.exe) is not yet implemented; if `pbcopy` is missing from PATH, fall back gracefully: paste inline and tell the user the skill doesn't support this platform yet.
