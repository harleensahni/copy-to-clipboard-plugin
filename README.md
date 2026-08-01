# copy-to-clipboard

A Claude Code skill that copies useful output — queries, shell commands, config snippets — straight to your clipboard via macOS `pbcopy`.

Two modes:

- **Proactive** — when Claude's response includes text you'll need to paste somewhere external (a Grafana query, a shell command to run yourself, a config snippet), it shows the text inline as usual and then asks whether to copy it to your clipboard.
- **User-invoked** — type `/copy-to-clipboard` to copy the most recent copyable block from Claude's last response, or name a target: `/copy-to-clipboard the sql query`. No confirmation prompt in this mode.

It deliberately skips things that don't belong on the clipboard: code that lives in a diff/commit, `file:line` citations, and secrets you didn't explicitly ask to copy.

## Requirements

- Claude Code
- macOS (uses `pbcopy`; Linux/Windows support via `xclip`/`wl-copy`/`clip.exe` is not implemented yet — the skill falls back gracefully and tells you)

## Install

```
/plugin marketplace add harleensahni/copy-to-clipboard-plugin
/plugin install copy-to-clipboard@harleen-skills
```

Then restart Claude Code (or run `/reload-plugins`). Invoke with:

```
/copy-to-clipboard:copy-to-clipboard [optional target]
```

The proactive mode activates on its own whenever a response contains paste-elsewhere text.

## Example

Proactive mode — you ask for something you'll paste elsewhere, and the skill offers the clipboard without you asking:

```
> what's the PromQL for p99 request latency by route?

  histogram_quantile(0.99,
    sum by (le, route) (rate(http_request_duration_seconds_bucket[5m]))
  )

  Paste that into Grafana Explore with the range set to at least 15m —
  the 5m rate window needs a couple of scrapes to settle.

  ┌─ Copy PromQL p99 latency query to clipboard? ─┐
  │  > Yes                                        │
  │    No thanks                                  │
  └───────────────────────────────────────────────┘

  Copied.
```

User-invoked mode — nothing was offered, or you want an earlier block. Name the target, or leave it off to grab the most recent one:

```
> /copy-to-clipboard the migration command

  Copied: the sqlx migrate run command.
```

## Layout

```
.claude-plugin/
├── plugin.json        plugin manifest
└── marketplace.json   marketplace catalog (this repo doubles as its own marketplace)
skills/
└── copy-to-clipboard/
    └── SKILL.md       the skill itself
```

Validated with `claude plugin validate --strict`.

## License

[MIT](LICENSE)
