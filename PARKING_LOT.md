# Parking lot

Ideas agreed on in principle but deferred. Not commitments; revisit
before building any of them.

## Styled messages: what's left

Styled messages are on for every subcommand (when stderr is a terminal,
with no `$NO_COLOR` or `--no-color`). Still open:

- **Verbose by default everywhere?** `shell` always shows its messages;
  open question whether `run`/`copy`/`ping` should too, now that the dim
  `›` info lines are less noisy. Would need a way to turn it back off
  (`verbose=no` in pewrc, or a `--quiet-info`).
- **Emoji icons.** Follow `pretty_style=emoji` for message icons too
  (❌ ⚠️ ✅ 🔌 🛑). Skipped for now: double-width glyphs complicate the
  status line's width math.
- **A `messages=plain` pewrc setting**, if styled output ever needs
  turning off on a terminal for good. `--no-color` already does it for
  one run, without setting `$NO_COLOR` globally.
- **Repeated pewrc warnings.** A bad `~/.pewrc` line is warned about on
  every `load_pewrc()` call (5-6 times per `run`). That's older than the
  styling, but more noticeable now. Parse it once and cache the result.

## A library API and `run --json`

Other programs (sysmatt-deploy's `scripts/headscalectl` first) want to
run remote commands through pew and get data back, not a terminal
display. Today everything takes the argparse `opts` namespace (~180
attributes), errors `sys.exit` via `die()`, output is printed and
coloured, and `run_host()` merges stderr into stdout, so a warning
lands inside a JSON payload a caller wants to parse. The pieces exist
(`resolve_hosts`, `resolve_connections`, `ssh_argv`, `run_host`).

- **`pew.api`**: e.g. `run(pattern, argv, timeout=, parallel=) ->
  [Result(host, rc, stdout, stderr, note, elapsed)]`. Raises exceptions,
  never prints, keeps stdout and stderr apart; inventory and connection
  rendering (ansible_host/user/port/key) the same as the CLI.
- **`pew run --json`** on top of it: the stable contract for shell and
  non-Python callers, and the way around the import path (pew lives in
  its own pipx venv, so `import pew` fails from another project's script).
- Then headscalectl's one `remote()` helper (plain ssh today) switches
  to it.

## Pulling remote files, with an `--agent` mode

The reverse of `pew copy`: fetch a file from each host into a local
directory, one copy per host. With `--agent DIR`, as on `run`: a new
folder per run and a `SUMMARY` saying which hosts delivered, which
didn't have the file, and which were down. Name still open (`pew fetch`,
`pew pull`).
