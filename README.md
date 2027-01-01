# pew

Run a command, push a file, or diff a file (optionally in parallel) across a set of systems —
using your existing Ansible inventory as the source of truth for what
those systems are.

If you want to pew pew your foot off, pew is the tool for you!

`pew` is a from-scratch, modern rewrite of the ideas in an old internal
Perl tool called `mew` (1998–2001), which did the same job by reading a
hand-maintained `.mewrc` file of hosts and groups. `pew` drops that
entirely in favor of Ansible inventory, drops legacy rsh/PKIDO transport
in favor of plain SSH, and is dependency-free (pure standard library —
see **Install** below for the couple of ways to get it onto your
machine). It is **not** a drop-in replacement — flags and behavior are
deliberately reimagined, not ported 1:1. The old `mew` remains as-is for
anything still depending on it.

## Requirements

- Python 3.10+ (already on any current Debian/Ubuntu/Raspberry Pi OS box)
- `ansible-core` (for the `ansible` command — used to resolve host
  patterns and render each host's connection variables; `pew` never
  reads inventory files itself)
- `ssh` / `scp` / `rsync` / `diff` on `PATH`, with whatever host-key/
  agent/config setup you already use to reach these systems manually
  (`rsync` is used for `copy`'s file transfer; `scp` is only used for
  `diff`'s fetch)

No third-party Python dependencies — it only shells out to the tools
above.

## Install

Symlink it onto your `PATH` (the `pew` script resolves symlinks to find
its sibling `src/` directory, so this works from wherever you keep the
clone, and a `git pull` here updates it in place):

```sh
ln -s "$(pwd)/pew" ~/bin/pew      # or /usr/local/bin, wherever you keep personal tools
```

Or, for an isolated install that doesn't depend on keeping the clone
around, use [pipx](https://pipx.pypa.io/):

```sh
pipx install .
```

(`pipx install --editable .` instead, if you're developing pew itself —
edits to `src/pew.py` take effect immediately without reinstalling.)

For a system-wide install available to every user on the box (instead of
just yourself), add `--global`. This installs to `/opt/pipx` and
`/usr/local/bin` rather than your own `~/.local/...`, so it needs root:

```sh
sudo pipx install --global .
```

pipx also installs four shortcuts, `pes` (= `pew shell`), `per`
(= `pew run`), `pez` (= `pew run -P -Z`, plus color, the live
status footer, a remote tty and an up-hosts-only pre-scan) and `pewp` (= `pew ping`) — see
[Shortcuts](#shortcuts-pes-per-pez-and-pewp). With the symlink install,
add them yourself:

```sh
ln -s "$(pwd)/pew" ~/bin/pes
ln -s "$(pwd)/pew" ~/bin/per
ln -s "$(pwd)/pew" ~/bin/pez
ln -s "$(pwd)/pew" ~/bin/pewp
```

## Testing against real hosts

`dockerland-tests/` has a suite of scripts (one per feature area, plus a
10-container stress test) that exercise `pew` end-to-end against real
`sshd` containers — ubuntu and rocky — brought up on demand via
`dockerland`, a companion container-harness tool, rather than
hand-rolled shims. Run `dockerland-tests/run_all.sh` for the whole
suite, or any `dockerland-tests/NN_*.sh` script individually.

## How host selection works

Every subcommand takes an **Ansible host pattern**, either as HOST,
the first positional argument, or with `--hosts`/`-l`:

```sh
pew run web -- uptime              # same as: pew run --hosts web -- uptime
pew copy web app.conf /etc/app/    # same as: pew copy -l web app.conf /etc/app/
pew list 'web:&staging'
```

With `--hosts`/`-l` there is no HOST positional, so the first positional
is the command (`run`) or the first file (`copy`, `diff`). Giving both is
an error. Options can go before or after HOST. For `run`, everything from
the command onward is the command's, its own flags included.

The pattern is resolved via:

```sh
ansible '<pattern>' --list-hosts
```

That means anything Ansible's pattern language supports works here,
with no extra logic in `pew` itself:

| Pattern | Meaning |
|---|---|
| `webservers` | everything in the `webservers` group |
| `all` | every host in inventory |
| `web1,web2,db1` | an explicit list |
| `webservers:dbservers` | union of two groups |
| `webservers:&staging` | intersection — in `webservers` *and* `staging` |
| `webservers:!canary` | `webservers` *except* `canary` |
| `~web\d+\.example\.com` | regex match |

The host is optional if `~/.pewrc` sets `hosts_default=`, which is
useful if you mostly run pew against the same group. Since the first
positional is always HOST, you skip it by passing `-` in its place, or
`--` before a `run` command (nothing after `--` is ever HOST):

```sh
pew run - uptime                   # hosts_default=
pew run -- uptime                  # hosts_default=
pew list                           # hosts_default= (list/facts have no other positionals)
pew diff - /etc/app/app.conf       # hosts_default=
```

An explicit HOST or `--hosts` always overrides it. With neither set,
pew errors out rather than silently defaulting to `all`.

A pattern that matches nothing is an error, and pew lists the inventory
hosts and groups that look like what you typed (on stderr), so a typo
or a missing domain doesn't send you off to grep the inventory:

```
$ pew run aplha uptime
pew: error: host pattern 'aplha' matched no hosts
similar hosts:
  alpha-rtr.example.com
```

Suggestions are names containing what you typed, then close spellings of
a name or any `.`/`-`/`_`-separated part of it, up to 10 of each. In a
compound pattern (`web:&stagin`) only the terms that aren't already a
host or group name are looked up.

### Which inventory does it use?

In order, first one found wins:

1. `--inventory PATH` / `-i PATH` on the command line
2. `$PEW_INVENTORY` environment variable
3. `inventory=` line in `~/.pewrc`
4. Whatever Ansible itself resolves on its own (`ANSIBLE_INVENTORY` env
   var, `ansible.cfg`'s `inventory=` setting, falling back to
   `/etc/ansible/hosts`) — this is **current-directory sensitive**,
   since Ansible searches for `./ansible.cfg` first.

For a tool you expect to run identically no matter what directory
you're standing in, set a durable default with `~/.pewrc`:

```sh
cat > ~/.pewrc <<'EOF'
inventory=/etc/ansible/hosts
EOF
```

`~/.pewrc` is `key=value` lines; blank lines and lines starting with
`#` are ignored. The value for `inventory` can point at a single
inventory file *or* a directory (Ansible will merge every inventory
source found inside it, same as it does for `ansible.cfg`'s
`inventory=` setting). **Point it at the actual inventory file or a
dedicated inventory-only directory — not your whole Ansible project
root.** If you hand Ansible a directory, it treats every file inside as
a potential inventory source (recursively), so pointing at a project
root that also has `roles/`, `playbooks/`, etc. makes Ansible try to
parse all of that as inventory too, which fails in confusing ways.

`$PEW_INVENTORY` is handy for a one-off shell session (e.g. testing
against a different inventory) without touching `~/.pewrc` or having
to remember `--inventory` on every invocation.

Pass `--pewrc PATH` (or set `$PEW_PEWRC`; `--pewrc` wins if both are
set) to use a different rc file entirely — it replaces `~/.pewrc` for
every setting on this page (`inventory=`, `ansible_config=`,
`hosts_default=`, `timestamp_format=`, `extra_vars=`, `color=`, `pretty=`,
`pretty_style=`, `tty=`, `sort=`, `slow=`, `scale=`, `wait=`, `persist=`, `bell=`). Useful for per-project config,
or for testing.

### What about the rest of `ansible.cfg`?

`inventory=` only tells `pew` which inventory *source* to use — it
doesn't give Ansible your project's `ansible.cfg`, which may carry
settings `pew` has no other way to pass through: `vault_password_file`
(needed if any inventory/group_vars/host_vars content is
vault-encrypted), `roles_path`, callback plugin config, etc. Ansible
only auto-discovers `./ansible.cfg` relative to your *current
directory* — which is why a command can work when you `cd` into your
Ansible project tree and fail everywhere else.

Set `ansible_config=` in `~/.pewrc` to fix this the same durable,
cwd-independent way:

```sh
cat >> ~/.pewrc <<'EOF'
ansible_config=/path/to/your/ansible-project/ansible.cfg
EOF
```

`pew` exports this as the `ANSIBLE_CONFIG` environment variable before
every `ansible`/`ansible-inventory` call it makes — unless
`ANSIBLE_CONFIG` is already set in your environment, in which case that
always wins and `~/.pewrc` is left alone.

> **Caution:** once `vault_password_file` is configured, Ansible hands
> `pew` already-decrypted values — vaulted variables become
> indistinguishable from any other inventory variable. `pew facts`
> dumps every inventory variable for every matched host, and `--debug`
> (on any subcommand) pretty-prints the raw gathered facts/vars JSON to
> stderr — either one will print vaulted secrets in plaintext to your
> terminal. Be careful where you run these and where that terminal
> output ends up (screen recordings, shared sessions, shell scrollback
> capture/logging, CI job output, etc).

## How pew connects to each host

`pew` dials each host the way Ansible would. It renders a handful of
Ansible connection variables per host — through Ansible itself, with a
local `ansible -m debug` call that opens no SSH connections — and builds
the `ssh`/`scp`/`rsync` command from them:

| Variable | Becomes |
|---|---|
| `ansible_host` | the address dialed (default: the inventory name) |
| `ansible_user` | `user@` (default: your ssh config / local username) |
| `ansible_port` | `-o Port=N` |
| `ansible_ssh_private_key_file` | `-i KEY` |
| `ansible_ssh_common_args` | appended to `ssh`, `scp`, and `rsync`'s ssh |
| `ansible_ssh_extra_args` | appended to `ssh` and `rsync`'s ssh (not `scp`, same as Ansible) |

Because Ansible does the rendering, templated values work exactly as
they do in a playbook — `group_vars` logic, `-e` overrides and all. So
an inventory that switches connection paths with a toggle:

```yaml
# group_vars/all.yml
connect_via_tailnet: false
ansible_host: >-
  {{ (inventory_hostname.split('.')[0]) ~ '.ts.example.com'
     if (connect_via_tailnet | bool) else inventory_hostname }}
ansible_ssh_common_args: "-o HostKeyAlias={{ inventory_hostname }}"
```

is followed by `pew` the same way `ansible-playbook` follows it:

```sh
$ pew run --hosts web1.example.com -n -- uptime
web1.example.com: ssh -o HostKeyAlias=web1.example.com web1.example.com uptime

$ pew run --hosts web1.example.com -n -e connect_via_tailnet=true -- uptime
web1.example.com: ssh -o HostKeyAlias=web1.example.com web1.ts.example.com uptime
```

A host's *identity* is always its inventory name — only the address
dialed changes. The output label, `{}` substitution, `--log-prefix`
file names and `--hosts` patterns all use the inventory name.

If a host's variables fail to render (e.g. an undefined variable in its
`ansible_host` template), `pew` warns and falls back to dialing its
inventory name directly with no extra options.

`ansible_connection` is not consulted — `pew` always uses ssh.

### Extra vars: `-e` and `extra_vars=`

`--extra-vars`/`-e VARS` (repeatable, on every subcommand) is passed
through to every `ansible` call `pew` makes — connection rendering and
`--where` fact-gathering. To make one the default, set it in `~/.pewrc`:

```
extra_vars=connect_via_tailnet=true
```

`extra_vars=` goes first and any `-e` flags after it, so the command
line wins (`-e connect_via_tailnet=false` overrides the line above).
Multiple vars go on one line, space-separated, same as Ansible's own
`-e 'a=1 b=2'`.

### Remote user

`--remote-user`/`-U USER` (available on all six subcommands, including
`list`/`facts` — since `--where`'s fact-gathering opens SSH connections of its
own, even `list --where` needs this) overrides `ansible_user` with one
user for every matched host in the invocation:

```sh
pew run --hosts webservers --remote-user deploy -- systemctl status app
```

`--root` is shorthand for `--remote-user root`. The two are mutually
exclusive — passing both is an error rather than one silently winning.

The confirm-loop prompt and `--dry-run` output always show the full
connection command being used (e.g. `ssh -o Port=2222 root@10.0.0.5 ...`),
so you can see exactly where and as whom you're about to act before
anything runs.

## Targeting by fact or variable — `--where`

`--hosts` selects by Ansible inventory group/pattern. `--where` narrows
that selection further by matching against gathered Ansible **facts**
(actual system state — OS, version, hardware) *and* **inventory
variables** (`ansible_user`, anything from `group_vars`/`host_vars`,
inline inventory vars) merged into one namespace, gathered facts winning
on key collision — same precedence Ansible itself uses:

```sh
pew run --hosts all --where ansible_distribution=Ubuntu \
    --where ansible_distribution_major_version=26 -- uptime

pew list --hosts all --where custom_group_var=some_value
```

`KEY` is a dotted path, so nested facts/vars are reachable too — `[]`
means "any element of this list", `[N]` a specific index:

```sh
pew list --hosts all --where ansible_default_ipv4.address=10.0.0.5
pew list --hosts all --where ansible_mounts[].mount=/data
pew list --hosts all --where ansible_mounts[0].fstype=ext4
```

`KEY<op>VALUE`, repeatable and AND-ed together. `<op>` is one of:

| op | meaning |
|---|---|
| `=` | equality (exact string match) |
| `!=` | not equal — on a `[]` list path, true only if *no* element equals the value (the logical negation of `=`, not just "flip the comparison") |
| `<` `>` `<=` `>=` | numeric comparison if both sides parse as numbers, string/lexicographic comparison otherwise |
| `~=` | regex search (`re.search`, unanchored — add `^`/`$` yourself for anchoring); invalid patterns are rejected immediately with a clear error, before anything runs |

```sh
pew list --hosts all --where 'ansible_distribution_major_version>=24'
pew list --hosts all --where 'ansible_distribution!=Ubuntu'
pew list --hosts all --where 'ansible_kernel~=^6\.'
```

Quote the whole `KEY<op>VALUE` — `<`, `>`, and `!` are shell-special in
most shells (redirection, history expansion) and will misbehave
unquoted.

Available on `list`/`run`/`copy`/`diff`/`facts` alike, same as `--hosts`
itself — `pew list --hosts X --where Y` to preview exactly who'll be hit, then
reuse the same flags on `run`/`copy`/`diff`.

How it works: after `--hosts` resolves the candidate list, `pew` runs
`ansible-inventory --list` (cheap — just reads config, no connection)
for inventory variables, and `ansible <candidates> -m setup -a
"filter=..."` against just that candidate set (not your whole
inventory) for facts, then filters locally against the merged result.
This is a genuine live gather every time, not a cached read — `ansible
-m setup` run ad-hoc like this always connects and re-gathers,
regardless of any `fact_caching` you have configured in `ansible.cfg`.
(`fact_caching`'s cache-skip behavior is implemented as part of a
*play's* implicit `gather_facts` step, which ad-hoc mode doesn't have —
it always executes the exact module you asked for. A successful gather
here does still write through and refresh that cache for your other,
playbook-based Ansible usage, it just never reads from it itself.) `pew`
doesn't maintain any cache of its own. Fact-gathering honors
`--remote-user`/`--root`, same as everything else; the
inventory-variable read needs no connection at all.

A host that can't be reached during fact-gathering is only excluded (with
a warning) if it *also* doesn't match on inventory variables alone — if
your `--where` clauses are fully satisfied by inventory data, an
unreachable host still matches normally, since no connection was ever
needed to answer that particular question.

**Controller-side connections.** Some hosts have an `ansible_connection`
that runs ordinary modules like `setup` on the controller rather than
on the target: `local`, `network_cli`, `httpapi` and `netconf`
(including the prefixed spellings, such as
`ansible.netcommon.network_cli`). Network gear like a MikroTik on
`network_cli` is the usual case. If pew gathered facts for those hosts,
the facts would describe the machine you're running pew on, so a router
would "match" `ansible_distribution=Ubuntu`. Instead, pew never gathers
facts for them. `--where` judges them on inventory variables alone, so
`--where 'ansible_network_os~=routeros'` still finds them, and they
don't count as unreachable. `-v` lists which hosts this applied to.
`pew facts` shows a note in place of their facts, followed by their
inventory variables. Container, VM and Windows connections (`docker`,
`incus`, `winrm`, …) run `setup` inside the target, so their facts are
gathered as usual. `pew run`/`shell` aren't affected: they always use
plain ssh, which works fine for running RouterOS commands.

## Verbose and debug output

Available on all six subcommands, both writing to stderr so they
never mix into piped/redirected stdout:

- `--verbose`/`-v` — high-level narration of what `pew` is doing:
  resolving hosts, gathering facts, how many matched, etc.
- `--debug`/`-d` — everything `--verbose` shows, plus raw data: the
  exact `ansible`/`ssh`/`scp`/`rsync` command line for every operation,
  and a pretty-printed JSON dump of whatever `--where` gathered from
  each host (see the **Caution** under `ansible_config=` above if any
  inventory content is vault-encrypted).

```sh
$ pew list --hosts webservers --where ansible_distribution=Ubuntu --debug
pew: debug: inventory from --inventory: ...
pew: resolving hosts for pattern 'webservers'
pew: debug: + ansible webservers --list-hosts
pew: resolved 3 host(s)
pew: debug: + ansible-inventory --list
pew: gathering facts (ansible_distribution) for 3 host(s)
pew: debug: + ansible web1,web2,web3 -m setup -a filter=ansible_distribution
pew: debug: gathered facts:
{
  "web1": { "ansible_distribution": "Ubuntu" },
  ...
}
pew: 2/3 host(s) matched --where filter(s)
web1
web2
```

Silent by default — neither flag adds any output unless passed.

### Styled messages

When stderr is a terminal, all of pew's messages (errors, warnings,
`-v` lines, every subcommand) are styled: an icon and color per kind (`✘`
error, `▲` warning, a dim `›` for `-v` narration), hostnames and counts
in bold, and flags, `~/.pewrc` settings and paths in cyan. A long list
of hosts in an error (a pattern's no-match suggestions, `shell`'s
"matched N hosts") is laid out in columns. `run`/`copy`'s closing
`N/M host(s) failed: ...` becomes a red `✘` line. With stderr piped or
redirected, `$NO_COLOR` set, or `--no-color` passed, you get the same
plain `pew: warning: ...` text as always, with no escapes.

## Subcommands

Any unique prefix of a subcommand works in place of its full name:
`pew r` / `pew ru` is `pew run`, `pew s` / `pew sh` is `pew shell`,
`pew l` is `pew list`, and so on. An exact name always wins, and a
prefix matching more than one subcommand is an error that names the
candidates — never a guess. Since a future subcommand can make today's
short prefix ambiguous (a `sync` would turn `s` into an error), **use
full names in scripts**; prefixes are for typing.

### Shortcuts: `pes`, `per`, `pez` and `pewp`

Run under the name `pes`, pew acts as `pew shell`; under `per`, as
`pew run`; under `pewp`, as `pew ping`. Under `pez` it acts as `pew run --parallel --yes` with
[`--color`](#--color--hostname-colored-by-exit-status),
[`--pretty`](#--pretty--live-status-while-it-runs),
[`--tty`](#--tty--a-remote-terminal-so-tools-keep-their-color) and
[`--only-up`](#--only-up--skip-hosts-that-are-down) turned on.
Everything after is passed through unchanged:

```sh
pes alpha                            # pew shell alpha
pes alpha --root -- htop             # pew shell alpha --root -- htop
per web uptime                       # pew run web uptime
pez web uptime                       # pew run -P -Z -C -T -u --pretty web uptime
pewp web                             # pew ping web
pewp web --tcp                       # pew ping web --tcp
```

`pez` turns color, the footer, the tty and the pre-scan on the same
soft way `color=yes`, `pretty=yes` and `tty=yes` in `~/.pewrc` do, not
as literal flags. So `pez web -f ...` and `pez web -q ...` still work
(just without hostname color), `--no-color`, `--no-pretty`, `--no-tty`,
`--no-only-up` and `$NO_COLOR` turn them off, and piped output stays
plain. Network gear is left off the tty by itself, see
[`--tty`](#--tty--a-remote-terminal-so-tools-keep-their-color).

It's keyed on the name pew was invoked as, so it works the same for the
pipx entry points and for a symlink to `./pew` (see **Install**).

### `pew list` — see who a host pattern resolves to

```sh
pew list webservers
pew list 'webservers:&staging' --sort
```

HOST and `--hosts`/`-l` work identically across every subcommand, `list`
included. That's deliberate: run `pew list X` to see exactly who `X`
resolves to, then reuse that same `X` on `run`/`copy`/`diff` and know
you're hitting the same set of systems. There's no implicit "all hosts"
default: omitting HOST falls back to `~/.pewrc`'s `hosts_default=` if
set (see **How host selection works** above), or errors out if that
isn't set either.

Prints one hostname per line — pipe it into `xargs`, a `for` loop,
whatever.

### `pew groups` — see every group and its hosts

```sh
$ pew groups
database  : db1.example.com
prod      : db1.example.com web1.example.com web2.example.com
routers   : alpha-rtr.example.com qth0-router.example.com
web       : web1.example.com web2.example.com
```

One line per inventory group, sorted, hosts sorted within each. A
group's hosts include those of its child groups (`prod` above is
`[prod:children] web database`), so each line is exactly what that group
name resolves to as HOST. `all` is left out; `ungrouped` appears only if
some host is in no other group. Takes no HOST — it describes the whole
inventory (`-i`/`--pewrc` still apply). Ansible itself drops groups with
no hosts, so they don't appear.

### `pew facts` — explore facts and inventory variables

```sh
pew facts webservers
pew facts --hosts webservers --match-keys 'ansible_mounts' --match-values 'ext4'
```

Dumps everything `--where` can see for each host — gathered facts *and*
inventory variables, kept as two separate, clearly labeled sections
(unlike `--where`'s merged view) so you can see exactly which source a
value came from, and immediately spot a collision if one exists. Every
key is shown flattened to the same dotted/bracket path `--where` expects
(`ansible_mounts[0].fstype`, `ansible_default_ipv4.address`, ...) — a
line out of `pew facts` is directly usable as a `--where` clause by just
appending `<op>value` — that symmetry is the whole point of this command.

Unfiltered, this is a *lot* of output — every fact `ansible -m setup`
gathers, for every matched host, plus every inventory variable — see the
**Caution** under `ansible_config=` above if any of those are
vault-encrypted. Narrow it with:

- `--match REGEX` — show a row if REGEX matches the key **or** the value
- `--match-keys REGEX` — only the key path
- `--match-values REGEX` — only the value

All three are repeatable and AND together (including with each other):
`--match-keys foo --match-keys bar --match-values baz` means key matches
`foo` AND key matches `bar` AND value matches `baz`. Same regex engine
and unanchored-search semantics as `--where`'s `~=`, validated at parse
time. `--hosts`/`--where`/`--remote-user`/`--root` all work here too, to
narrow *which hosts* get dumped — same as everywhere else.

If a section ends up with nothing after filtering, that's shown
explicitly (`(no matches out of N facts discovered)`), not silently
omitted — so you can tell "checked, found nothing" apart from an error.
`--verbose` adds a per-host summary line (`N/M facts matched`, `N/M vars
matched`) to stderr.

**Collisions**: if an inventory variable happens to share a name with a
gathered fact (rare, but a user-defined `group_vars`/`host_vars` entry
can do this), both sections show a `*** WARNING ***` line above the
colliding rows, since — as with `--where` — the fact silently wins and
the variable is shadowed. This is the one place `pew` actively surfaces
that shadowing rather than just applying it quietly.

### `pew run` — run a command on each host

```sh
pew run webservers uptime
pew run --hosts webservers -- uptime     # the same
```

By default this asks per host before running (see **Confirm loop**
below). Add `--yes`/`-Z` to just run everywhere without asking.

Use `{}` in the command as a hostname placeholder:

```sh
pew run --hosts webservers --yes -- echo "I am {}"
pew run --hosts webservers --yes -- tail -n 50 /var/log/{}-app.log
```

If `{}` isn't present, the identical command runs on every host as-is.

Because the command has its own flags/arguments, put `--` before it so
`pew`'s own argument parser doesn't try to interpret them:

```sh
pew run --hosts webservers --yes -- df -h /var
```

Useful flags:

```sh
# Run concurrently across every matched host instead of one at a time
pew run --hosts webservers --parallel -- systemctl status nginx

# Cap concurrency (default with --parallel is "all hosts at once")
pew run --hosts webservers --parallel --jobs 5 -- apt list --upgradable

# Kill any host's command that hasn't finished in 10s
pew run --hosts webservers --yes --timeout 10 -- some-slow-check

# By default a failure on one host stops the run; keep going anyway
pew run --hosts webservers --yes --continue-on-fail -- risky-command

# Also save each host's output to backup.<hostname> (appended to if it exists)
pew run --hosts webservers --yes --log-prefix backup -- tar -cf - /etc | gzip

# Same, but overwrite each backup.<hostname> instead of appending
pew run --hosts webservers --yes -y backup --no-append -- tar -cf - /etc | gzip

# One '### HOSTNAME ###' banner per host instead of prefixing every line
pew run --hosts webservers --yes --multiline -- cat /etc/os-release

# No hostname labeling at all, just raw output
pew run --hosts webservers --yes --quiet -- hostname

# Green hostnames for hosts that exited 0, red for the rest
pew run --hosts webservers --yes --parallel --color -- systemctl is-active nginx
```

`--parallel` always runs without prompting (there's no meaningful way to
ask "run on this host?" one at a time when they're all launched at
once) — by default, output is buffered per host and printed as each one
finishes, so lines from different hosts never get interleaved mid-line.

The commands of a `--parallel` run get no keyboard input: hosts can't
share one keyboard, and trying to could leave the run hanging. A pipe or
file into `pew` still gets through. To type something into a command, run
it on one host at a time, or use `pew shell`.

#### `--sort` — hostname order

`--sort`/`-r` processes hosts in natural hostname order, where digit
runs compare as numbers, so `node2` comes before `node10`. A serial run
then prints its results in that order too.

With `--parallel`, hosts also launch in that order, and results print
in it. Each host's output appears as soon as it and every host before
it have finished, not only once the whole run is done. So one slow host
holds back the hosts after it, and they all print when it finishes.
With [`--pretty`](#--pretty--live-status-while-it-runs) the footer's
counts line shows how many finished hosts are waiting their turn, as
`(3 held)`.

```sh
pew run --hosts webservers --parallel --sort -- uptime
```

`--parallel --follow` streams interleaved live lines, which can't be
sorted, so an explicit `--sort` there is an error. Serial `--follow
--sort` is fine.

Put `sort=yes` in `~/.pewrc` to sort by default, and `--no-sort` turns
it off for one run. That default also applies to `list`, `diff`, and
the like. On `--parallel --follow` it just sorts the launch order and
doesn't error. `pez` doesn't turn on sorting, since it's built for speed
and quick feedback. Use `pez -r ...` when you want sorted output.

#### `--follow` — stream output live instead of waiting

```sh
pew run --hosts webservers --yes --follow -- some-slow-command
pew run --hosts webservers --yes --parallel --follow -- tail -n0 -f /var/log/app.log
```

By default `pew run` captures a host's *entire* output and only shows
it once that host's command has finished. `--follow`/`-f` instead
prints each line as it's produced — same name as `tail -f`/`docker
compose logs -f`/`kubectl logs -f`, and it means the same thing here.
It's independent of `--parallel`: serial `--follow` still confirms and
runs one host at a time, you just see that host's output live instead
of in silence until it completes; `--parallel --follow` streams every
host's output live and genuinely interleaved (like `docker compose logs
-f` across multiple services). The one thing it can't combine with is
`--multiline`, which needs the complete buffered output up front to
print its banner-then-block — `pew` will refuse that combination
outright rather than guess what you meant.

**The best part of this pairing**: combine `--follow` with
`--log-prefix`, and each `PREFIX.hostname` file is written to
line-by-line, flushed immediately, *as the command runs* — not just
written once at the end. That means you can genuinely `tail -f
PREFIX.hostname` in another terminal and watch a specific host's
progress in real time, even in the middle of a `--parallel` run across
dozens of hosts:

```sh
pew run --hosts webservers --yes --parallel --follow --log-prefix /tmp/rollout -- ./deploy.sh
# in another terminal:
tail -f /tmp/rollout.web3
```

`PREFIX.hostname` files are appended to by default, so a rerun adds to
the last one. Pass `--no-append` (`-Y`) to start each host's file fresh
instead. Only the files of hosts that actually run are overwritten: a
host that's skipped at the prompt, down under `--only-up`, or never
reached after a failure keeps its file from the earlier run. `-Y` without
`--log-prefix` is an error; `--append` states the default explicitly.

To keep every run's logs side by side instead, add `--file-timestamp`
(`-F`). Files are then named `PREFIX.YYYYMMDDHHMMSS.hostname`, using the
`--ts` format. The stamp is taken once when `pew` starts, so every file
from one run shares it and they sort together. `--verbose` prints the
stamp. `-F` also needs `--log-prefix`; `-Y` is accepted alongside it but
makes no difference, since each run's files are new.

```sh
pew run --hosts webservers --yes -y /tmp/rollout -F -- ./deploy.sh
ls /tmp/rollout.*    # /tmp/rollout.20261220153012.web1, ...web2, ...
```

#### `--agent DIR` — save a run for a script or an AI agent

```sh
pez webservers --agent ~/results -- systemctl is-active nginx
```

Your screen stays as usual, footer and colored hostnames included, while
the output is also saved in a form that's easy for a program to read.
Each run gets a folder of its own, so the same `DIR` works every time and
nothing is overwritten:

```
~/results/20270101103015/SUMMARY
~/results/20270101103015/web1.example.com
~/results/20270101103015/web2.example.com
```

Each host that ran has a file with its output. `SUMMARY` has what the
files can't show: the command, when it ran, how it went on every host,
and which hosts didn't run at all.

```
command:  systemctl is-active nginx
started:  2027-01-01 10:30:15
ended:    2027-01-01 10:30:19
state:    finished
hosts:    1 ok, 1 failed, 1 down

web1.example.com  ok           exit 0
web2.example.com  failed       exit 3
web3.example.com  down         timeout
```

- `state` is `unfinished` while it runs, and stays that way if `pew` is
  killed. After Ctrl-C it's `interrupted`.
- A host is `ok`, `failed`, `down` (see `--only-up`), `skipped` (at the
  prompt), `interrupted`, or `not run`.
- To make the output plain, the command runs without a remote terminal
  (also as `pez`), with `NO_COLOR=1` and `COLUMNS=200` set. Network
  devices get the command alone, as with `--tty`. It runs only once, so
  its output is plain on your screen too.
- It gets no keyboard input. A pipe into `pew` still works.
- A second run in the same second gets `-2` after the time. Only you can
  open the folders.
- **The command is saved as you typed it**, so don't put a password in it.
- It can't be combined with `--tty`, `--log-prefix`, `--file-timestamp`,
  `--no-append` or `--append`. With `--dry-run` nothing is saved.

#### Timestamps

Available on `run` and `copy` (the two subcommands with real output to
timestamp — `list`/`diff`/`facts` don't have this option). Most useful
with `--follow`/`--parallel`, where knowing exactly *when* a line showed
up is otherwise easy to lose track of, but it's harmless and available
across the board:

```sh
pew run --hosts webservers --yes --timestamp -- some-command
pew run --hosts webservers --yes --parallel --follow --ts -- some-command
```

Four mutually exclusive options (pick one — combining them is
ambiguous, so `pew` rejects that outright rather than silently picking
a winner):

- `--timestamp`/`-t` — prefixes each line with `2026-08-07 14:23:01`
  (`%Y-%m-%d %H:%M:%S`) by default. Full date and time, sortable as
  plain text, deliberately locale-independent — *not* `%c` ("locale's
  appropriate representation"), which would silently format differently
  depending on whoever's `$LC_TIME` happens to be set to, which is
  exactly what you don't want from a shared ops tool's timestamps.
- `--strftime FORMAT` — same idea, your own [strftime
  format](https://docs.python.org/3/library/datetime.html#strftime-and-strptime-format-codes).
- `--ts` — "Matt's correct timestamp." Shorthand for `--strftime
  '%Y%m%d%H%M%S'` (compact, sortable, filename-safe).
- `--tss` — Matt's correct timestamp, with subseconds. Shorthand for
  `--strftime '%Y%m%d%H%M%S.%f'` (same, with microsecond precision —
  `%f` is Python's only fractional-seconds directive, so this is 6
  digits, not milliseconds).

Want a different default for bare `--timestamp` (e.g. `DD/MM/YYYY` if
that's your convention)? Set it once in `~/.pewrc`:

```sh
cat >> ~/.pewrc <<'EOF'
timestamp_format=%d/%m/%Y %H:%M:%S
EOF
```

`--strftime`/`--ts`/`--tss` still override this when given explicitly —
`timestamp_format=` only changes what bare `--timestamp` defaults to.

**Timestamps are terminal-only.** They're never written into
`--log-prefix` files, which stay exactly as clean as they'd be without
`--timestamp` — the whole point of a plain per-host log file is that it
reads as if you'd run the command directly on that host, and timestamp
noise on every line works against that.

#### `--color` — hostname colored by exit status

`--color`/`-C` prints each hostname (the `host:` prefix, or the
`### HOST ###` banner with `--multiline`) in green if that host's
command exited 0 and red otherwise. The failure summary's hostnames
turn red as well. Color only appears when stdout is a terminal, so
piping or redirecting pew's output never puts escape codes in a file.

You can't combine it with `--follow`, because those lines print before
the exit status is known. You also can't combine it with `--quiet`,
since quiet output has no hostname to color. Either pairing is an error.

To have it on by default, put `color=yes` in `~/.pewrc`. `--no-color`
turns it off for a single run, and so does setting `$NO_COLOR`. An
explicit `--color` still wins over `$NO_COLOR`. The `~/.pewrc` default
quietly does nothing on `--follow`/`--quiet` runs, so those keep working
with no color.

#### `--tty` — a remote terminal, so tools keep their color

Over plain ssh, the remote command's output is a pipe, so most tools
turn their color off. `--tty`/`-T` runs it on a pseudo-terminal instead
(`ssh -tt`), so `ls`, `grep`, `git`, `systemctl` and friends color and
format their output just as they would in an interactive session:

```sh
pew run web -T -- systemctl status nginx
```

The remote terminal is sized to fit pew's own: its width is pew's
terminal width minus the prefix pew adds to every line (any timestamp,
then the padded `host: ` label), so remote output doesn't wrap. With
`--quiet` or `--multiline` there's no label, so it gets the full width.
When pew's stdout isn't a terminal it uses `$COLUMNS`, or 200 if that's
not set. It never goes below 40 columns, however long the hostnames.
The width is set once when the run starts, so resizing the window
mid-run doesn't change it.

To make that work, pew starts the remote command with a short shell
prefix (`--dry-run` shows it):

```sh
stty -onlcr cols N 2>/dev/null; export COLUMNS=N PAGER=cat GIT_PAGER=cat SYSTEMD_PAGER=cat;
```

which sets the size, stops the terminal turning each newline into
CR-LF, and swaps pagers for `cat`. Without the last part, `git log` or
`journalctl` would wait in `less` for a keypress that never comes. The
prefix needs a POSIX shell on the remote end, which network gear doesn't
have: a MikroTik hangs on it. So `tty=yes` and `pez` skip the tty for
hosts whose `ansible_connection` is `network_cli`, `httpapi` or
`netconf`. Use `--no-tty` for any other host without a POSIX shell.

Things that change on a tty:

- **stdin** is `/dev/null`, so nothing can be piped into the remote
  command. That also keeps ssh from switching your own terminal to raw
  mode.
- **Prompts wait for input.** Anything that asks for a password or a
  `[Y/n]` will sit there until `--timeout` kills it.
- **stderr** comes through the terminal, mixed in with stdout. pew
  combines them anyway, so you see the same lines either way.
- **ssh's own messages** are limited to errors (`-o LogLevel=ERROR`),
  which drops the "Connection to ... closed." line ssh prints after a
  tty session. A `LogLevel` in the host's `ansible_ssh_common_args` or
  `ansible_ssh_extra_args` still takes precedence.

Unlike `--color`, it works with `--follow` and `--quiet`, and output
comes through line by line as well, which suits `--follow`.

To have it on by default, put `tty=yes` in `~/.pewrc`. That default,
like the one `pez` sets, only applies when stdout is a terminal, and
`$NO_COLOR` turns it off. `--no-tty` turns it off for a single run. An
explicit `--tty` always applies, to network gear too, and even when you
pipe the output, in which case the escape codes go into the pipe too.

#### `--only-up` — skip hosts that are down

`--only-up`/`-u` probes every matched host first and runs the command
only on the ones that answered. The probe is the host's own ssh
command (same user, port, key and options as the real run) running
`true`, with `BatchMode=yes` so nothing stops to ask for a password or
host key. All hosts are probed at once (or `--jobs` at a time), even
for a serial run, since probing changes nothing.

```sh
pew run web -Z -u -- systemctl restart app
pew: warning: 2/12 host(s) down, skipped: web3 (timeout), web9 (auth)
```

A host is up if ssh got as far as running the command: any exit but
ssh's own 255 counts, so network gear with no `true` (it answers "bad
command") still passes. A down host gets a short reason: `timeout`,
`refused`, `auth`, `host key`, `unresolved`, `no route`, or ssh's last
error line. A new host not yet in `known_hosts` reads as `host key`,
since the probe can't ask about it. Down hosts don't count as failures:
the exit code and the failure summary cover only the hosts that ran.
If no host is up, pew stops with an error.

Each probe gets 10 seconds to connect and run `true`.
`--up-timeout SECONDS` changes that. `--dry-run` skips the pre-scan,
since it makes no connections. `-v` reports how many hosts were up and
how long the probe took. It works the same on `pew copy`, and `pez`
turns it on by default (`--no-only-up` turns it off).

With [`--pretty`](#--pretty--live-status-while-it-runs) the pre-scan
gets its own footer (hosts `probing`, `waiting`, counts of `up` and
`down`), which leaves one line behind before the run's footer starts:

```
pew: pre-scan done in 3.4s: ✔ 10 up  ✘ 2 down: web3 (timeout), web9 (auth)
```

#### `--pretty` — live status while it runs

`--pretty` keeps a status footer at the bottom of the terminal while
hosts run. It shows each running host with its elapsed time, the hosts
still waiting (on a `--jobs` slot, or their turn in a serial run), and
running counts. Results print above it as each host finishes:

```
alpha.example.com  :  14:02:11 up 41 days, load average: 0.12
─────────────────────────────────────────────
⠹ bravo.example.com    4.2s
⠹ charlie.example.com  1.1s
◌ waiting: delta.example.com, echo.example.com (+12)
✔ 1 ok  ✘ 0 failed  ⠹ 2 running  ◌ 14 waiting  6.3s
```

When the run ends the footer is erased, leaving just the results, the
usual failure summary and one final status line:

```
pew: warning: 1/17 host(s) failed: bravo.example.com (255)
pew: done in 12.4s: ✔ 16 ok  ✘ 1 failed
```

Ctrl-C also erases the footer. Queued hosts are cancelled instead of
being started, and the final line reports where the run got to:
`pew: interrupted after 3.1s: ✔ 4 ok  ✘ 0 failed  ■ 2 killed  ◌ 11 not run`.

It works with serial and `--parallel` runs, with `--follow` (streamed
lines print above the footer) and with `pew copy`. In serial mode the
footer steps aside while the confirm prompt waits for an answer.
`--pretty` implies `--color` wherever color applies.

The footer is drawn on stderr and only when stderr is a terminal. So
`pew run ... --pretty > results.txt` shows progress on screen while
the file gets only results, and piped runs never see escape codes.
`--dry-run` doesn't draw it.

Put `pretty=yes` in `~/.pewrc` to have it on by default, and
`--no-pretty` turns it off for one run. The footer uses single-width
symbols that line up in any terminal. For emoji instead
(🕐 ✅ ❌ ⏳), set `pretty_style=emoji`. Most terminals draw emoji two
columns wide, and a few don't agree on that, which can garble the
footer.

### `pew copy` — push file(s) to each host

```sh
pew copy webservers app.conf /etc/app/app.conf
pew copy --hosts webservers file1.txt file2.txt /etc/app/configs/
```

`SOURCE... DEST` — one or more local files followed by the remote
destination. With more than one source file (or a destination path
ending in `/`), the destination is treated as a directory and each file
keeps its own basename; with a single source and a destination that
doesn't end in `/`, it's an exact target path (a rename), same as `cp`,
unless that path is an existing directory on the host. Then, like `cp`,
the file goes inside it, keeping its name, and the owner and mode below
are applied to the file, never to the directory itself. Several sources
always mean a directory, with or without the `/`. Directories as sources
aren't supported; `copy` pushes files.

The transfer itself is done with `rsync` (not `scp`) specifically
because `rsync` writes to a temp file in the destination directory and
atomically renames it into place, rather than opening the existing
destination file directly. That means a pre-existing destination with
restrictive permissions (e.g. `0400` left over from an earlier push)
is never a problem — `rename()` only needs write access to the
*directory*, not the file being replaced. `rsync` over SSH also execs
the remote `rsync` binary directly, same as any other `ssh host <cmd>`,
so it isn't affected by hardened setups that lock down the `sftp-server`
subsystem `scp` relies on.

#### Ownership and mode

After the transfer, `pew` makes a best-effort attempt to `chown` the
remote file, then `chmod`s it. By default both are mirrored from the
**local** source file's own owner:group and mode — but since nothing
runs as root anymore, that's frequently not what you actually want
(your local uid/gid rarely means anything useful on the remote host).
Override any subset explicitly:

```sh
pew copy --hosts webservers --owner app --group app --mode 640 \
    app.conf /etc/app/app.conf
```

Any of `--owner`/`--group`/`--mode` you omit falls back to mirroring
the local file. The `chown` step is still not guaranteed to succeed —
if the SSH user doesn't have permission to change ownership, `pew`
prints a warning and moves on having still applied the mode bits. A mode
that can't be set (or the step's own `ssh` failing) gets a warning too,
naming the file it was meant for.
There's no `sudo` escalation built in; if you need that, run `pew copy`
as a user that already has the necessary rights, or fix ownership
out-of-band.

#### Output and `--log-prefix`

`rsync` is silent on success by default, so there's normally nothing to
show beyond a plain confirmation line. Add `--verbose` (or `--debug`,
which implies it, same as elsewhere in `pew`) to get `rsync`'s own
transfer output instead:

```sh
pew copy --hosts webservers --verbose app.conf /etc/app/app.conf
```

`--log-prefix PREFIX` works here exactly as it does on `run` — each
host's output (the real `rsync` output if `--verbose`/`--debug` was
used, otherwise the fallback confirmation line) is also appended to
`PREFIX.hostname`, or overwrites it with `--no-append`/`-Y`.

[`--pretty`](#--pretty--live-status-while-it-runs) works here too,
showing each host's rsync as running, waiting or done. So does
[`--only-up`](#--only-up--skip-hosts-that-are-down).

#### `--same` — push to the identical remote path

```sh
pew copy --hosts webservers --same /etc/app/app.conf /etc/app/other.conf
```

No `DEST` argument — each `SOURCE` (which must be an absolute path)
is pushed to that exact same path on the remote host. This is the
original `mew -c`'s behavior (it only ever supported same-path pushes,
never an arbitrary destination); `--same` is here for when you want
that "push in place" shape explicitly rather than typing the
destination path twice.

If that path is a directory on the host, `rsync` puts the file inside it
(`/etc/app.conf/app.conf`), which is never what pushing in place means,
so `pew` warns, naming where the file went. Owner and mode are applied
to the file, not the directory.

### `pew diff` — compare a local file against each host

```sh
pew diff webservers /etc/app/app.conf
```

Fetches the file from each host into a temp file, runs `diff -u`
against your local copy, and prints the result labeled by host, e.g.:

```
==> web1 <==
--- /etc/app/app.conf
+++ web1:/etc/app/app.conf
@@ -3,1 +3,1 @@
-listen 8080
+listen 8081
==> web2 <==
(no differences)
```

Differences found is normal output, not a failure — `pew diff` only
reports a host as failed if it couldn't actually fetch the file (e.g.
permissions, file missing, host unreachable).

### `pew ping` — watch every host respond, live

`pew ping` pings every matched host in parallel and draws them as a grid
of tiles that update as replies come in: green when the host is replying
fine, amber when it's slow or dropping some, red when it's down.

```sh
pew ping web                 # ICMP echo, once a second, until q or Ctrl-C
pew ping web --tcp           # TCP connect to each host's ssh port instead
pew ping web -p 443          # TCP to port 443 on every host
pew ping all -c 5 -q         # 5 probes each, then just the summary
```

```
pew ping · icmp · 4 target(s) · every 1s · 3m12s · graph 1m14s · scale 0–max  ✔ 2  ◐ 1  ✘ 1
db1.example.com                                                 ✘    192    100%     ----
      ··········································································
web1.example.com, web1-alt.example.com                          ✔    192      0%    3.4ms
3.6ms ▇█▇▇█▇▇▇█▇██▇▇█▇▇█▇▇█▇▇▇█▇██▇▇█▇▇█▇▇█▇▇▇█▇██▇▇█▇▇█▇▇█▇▇▇█▇██▇▇█▇▇█▇▇▇█▇
    0 ██████████████████████████████████████████████████████████████████████████
...
q quit · r reset · s scale                                   skipped, proxied: bastion-db
```

Each tile shows the hostname, then the number of probes, the loss so
far and the last round trip, and under that a sparkline of recent round
trips, newest at the right. A lost probe is a red `·`. The header says
how much time the sparklines cover (`graph 1m14s`: their width in
probes times `--interval`).

Each sparkline scales on its own, to the round trips it's showing, and
its left-hand gutter labels the top and bottom of that scale. On graphs
two or more rows tall, an amber `┈` in the gutter marks where the slow
threshold falls, when it's within the range shown. There are three
scales. `s` cycles through them while it runs, and `--scale` or
`scale=` in `~/.pewrc` picks the one it starts with:

- **`zero`** (the default, `0–max`): bars run from 0 to the slowest
  round trip shown. A steady host sits near the top with small ripples,
  and a spike stands out by squashing everything else.
- **`floored`**: bars run from the fastest round trip shown to the
  slowest, so jitter uses the whole height. The range is never narrower
  than a fifth of the slowest round trip, or 1ms, so a steady host's
  noise stays small.
- **`minmax`**: plain fastest to slowest, so any jitter at all fills
  the height. Best for seeing its pattern, but a host varying by 0.4ms
  looks the same as one varying by 300ms. Check the gutter.

Hosts are always sorted, and fill the screen top to bottom before
wrapping into another column, so a short list gets full-width sparklines.
Any spare height makes the sparklines taller. If the hosts don't all fit,
the tiles drop their sparklines. If they still don't fit, the last tile
reads `+N more`, with how many of those are down.

**Colors:**
- **Green:** replying, with no loss in the last 20 probes and the last
  round trip under the slow threshold.
- **Amber:** replying, but with some loss in the last 20 probes, or the
  last round trip over the threshold (200ms, or `--slow MS`, or `slow=`
  in `~/.pewrc`), or a refused TCP connection.
- **Red:** the last 3 probes were all lost, nothing has replied yet, or
  the name doesn't resolve.

**Keys:** `r` resets every host's stats and sparkline, `s` cycles the
sparkline scale, and `q` or Ctrl-C quits. On the way out the grid is cleared away, leaving a summary like
`ping`'s, one line per host. After an `r` it covers only the time since
the reset, and says so. It ends with a `Hosts Up:` line listing every
host that replied, comma-separated with no spaces, so you can paste it
straight into the next command (`pew run lo1,lo2,web3 -- uptime`). A
refused TCP connection counts as up. pew exits 1 if any host never replied, so
`pew ping web -c 3 -q && ...` works in scripts.

**What gets pinged:** the address `ssh` itself would connect to. pew
asks `ssh -G` for each host's effective config. That only parses config
and never connects, and it takes in the inventory's rendered connection
variables and your `~/.ssh/config`, so `Hostname` aliases are followed.
A host reached through `ProxyJump` or `ProxyCommand` can't be pinged
directly from here. It's skipped, and named in the footer and at the
end. Hosts whose names resolve to the same address are pinged once and
share a tile titled with all their names.

**ICMP** uses unprivileged ICMP sockets, so it needs no root. They're on
by default on most Linux distributions (`net.ipv4.ping_group_range`) and
on macOS. If they're not allowed, pew falls back to running the system
`ping` for each probe.

**TCP** (`--tcp`, or `--port`/`-p PORT`, which implies it) times a
connect to the host's ssh port (`ansible_port` or `~/.ssh/config`, else
22), then resets the connection. A refused connection still means the
host is up, so it counts as a reply. The tile turns amber with a
**REFUSED** badge, and its sparkline bars turn amber too. Expect sshd to
log each probe as a dropped connection.

**Timing:** `--interval/-I` sets the time between probes to each host
(default 1s). Probes are spread across the interval, not sent all at
once. A probe with no reply after `--timeout/-O` (default 1s, or the
interval if that's shorter) counts as lost.

When stdout isn't a terminal there's no grid. pew prints a line per
reply instead, like `web1: seq=3 time=2.1ms`, then the summary. `-q`
prints only the summary. `--no-color` or `$NO_COLOR` turns the colors off.

### `pew shell` — interactive ssh to exactly one host

```sh
pew shell alpha                      # login shell on alpha.example.com
pew shell alpha -e connect_via_tailnet=true
pew shell alpha --root -- htop       # run one command, with a TTY
pew shell -l 'web:&staging' --where ansible_hostname=web3
pes alpha --persist -- tmux new -A -s main   # survives drops and reboots
```

`shell` connects the same way every other subcommand does (see **How
pew connects to each host**), then hands your terminal over to `ssh`
completely. `ssh` runs as a child of `pew`, and job control (`~^Z`,
`fg`), window resizing and Ctrl-C behave exactly as with plain `ssh`.
`ssh`'s exit code is `pew`'s exit code.

**Waiting for a host that's rebooting:** before connecting, `shell`
checks that the host answers on its ssh port with an SSH banner, not
just an open port. If it doesn't, `shell` shows a spinner and retries
about once a second until it does, then connects:

```
pes: ⠹ waiting for web1 (10.0.4.12) to open tcp/22 · 1m12s · refused
pes: ✔ web1 is up after 1m14s
```

The end of the line is why the last attempt failed: `refused`,
`no route`, `timeout`, `unresolved`, or `open, but no ssh banner`. When
the host is already up, which is the usual case, there's no visible
delay and nothing is printed. The address and port come from `ssh -G`,
so they're what `ssh` itself dials, `~/.ssh/config` included.
Through a `ProxyJump`, the check is on the first hop, the host your
machine actually connects to. With a `ProxyCommand` there's nothing to
check, so it connects straight away. Each attempt allows 2s to connect,
so slow links still get through. `--wait-timeout SECONDS` gives up after
that long (exit 1). `--no-wait`, or `wait=no` in `~/.pewrc`, skips the
check entirely.

The terminal bell rings when the host comes up after a wait or after a
reconnect, so a tab or tmux window flags itself. Going straight in to a
host that's up never rings. `--no-bell` or `bell=no` turns it off.

`shell` is the interactive one, so it always says what it's doing on
stderr, no `-v` needed. Its messages start with the name you called it
by, so `pes: ...` under `pes`. On a terminal they're styled (see
[Styled messages](#styled-messages)), with `shell`'s own icons and
color per kind of message (`✔` up, `●` a session ending, `↻` a
countdown, `✘` a failure or error, `▲` a warning, `■` exiting), the
hostname, durations and counts in bold, exit codes green for 0 and red
otherwise, and the countdown's keys shown as key caps. A multi-line
error is indented under its first line. With stderr piped or
redirected, or `$NO_COLOR` set, the same messages come out as plain
text with no icons.

`-v` adds where it's connecting (`pes: › connecting to vm3 (10.77.0.3:22)
via hive1`), each change in why the wait is failing, kept on screen as
the boot progresses (`pes: › web1 tcp/22: no route → refused at 41.2s`),
a note when a `ProxyCommand` host can't be checked first, and whether
`--persist` added keepalives. If `ssh -G` fails, so there's no address
to check, `shell` always warns that it's connecting without waiting.

**Retrying through a jump host:** when `ssh` exits 255 (its
couldn't-connect code) within 10 seconds on a host reached through a
`ProxyJump` or `ProxyCommand`, `shell` retries after a 2-second
countdown. The jump host being up doesn't mean the VM behind it is.
Each failure is reported (`pes: ✘ couldn't connect to vm3 through hive1
· exit 255 after 0.4s · quick failure 1 of 3`). Press Enter to retry now,
or Ctrl-C to stop. After 3 quick failures in a row it gives up, since a
rejected key or a host-key mismatch fails fast every time.

**`--persist` — keep reconnecting:** whenever the session ends, for any
reason, `shell` says how it ended, counts down, and reconnects, waiting
for the host first:

```
pes: ● session to web1 was disconnected · exit 255 after 72m03s
pes: ↻ reconnecting in 4 · [Enter] reconnect now · [Ctrl-C] exit
```

A network drop, a remote `reboot`, the `~.` escape, and leaving with
`exit`, `logout` or Ctrl-D all reconnect. The way out is Ctrl-C during
the countdown, or during the wait for the host. `shell` then exits with
the last session's exit code. The countdown is `--persist-delay
SECONDS`, 5 by default. `persist=yes` in `~/.pewrc` makes it the
default, and `--no-persist` turns it off for a run.

A session that ends within 10 seconds counts as a quick failure, and
each one says so. After 3 in a row, the countdown backs off, doubling
each time up to a minute between tries
(`pes: ▲ warning: 3 sessions in a row ended within 10s, backing off to
10s between tries`). One that lasts longer resets it.

`--persist` also adds `ServerAliveInterval=5` and `ServerAliveCountMax=3`,
so a silent drop (Wi-Fi gone, a VPN flap) is noticed in about 15 seconds
instead of minutes. If the inventory or `~/.ssh/config` sets its own
`ServerAliveInterval`, that's left alone.

Pair it with tmux or screen on the remote side (`pes web1 --persist --
tmux new -A -s main`), and every reconnect drops you back into the same
session.

The host is given as a positional `HOST` or with `--hosts`/`-l` (not
both), and is an ordinary Ansible pattern — but after `--where`
filtering it must resolve to **exactly one** host. Otherwise `pew`
aborts and lists what it matched:

```
$ pew shell web
pew: error: 'web' matched 3 hosts; shell needs exactly one:
  web1.example.com
  web2.example.com
  web3.example.com
narrow the pattern (or use --where) to a single host
```

**Short names and substrings:** a plain name that matches nothing as an
Ansible pattern falls back to two looser matches against every
inventory host, most specific first:

1. **Short name** — `pew shell web1` finds `web1.example.com`.
2. **Substring**, case-insensitive — `pew shell qth0` finds
   `qth0-router.example.com`.

The first of these that matches anything decides — so `web1` still
finds `web1.example.com` even though `web10.example.com` also contains
`web1`. `pew` says what it picked on stderr
(`pew: › web1 → web1.example.com`), and if the deciding match is
ambiguous (say `pew shell router` with several routers), it aborts and
lists them, same as above. These matches are on host names only, never
group names. Only plain names (letters, digits, `.`, `-`, `_`) get the
fallback — a pattern with any Ansible pattern syntax (`*`, `:`, `,`,
...) is taken as written. And
unlike `run`/`copy`/`diff`, `shell` never falls back to `~/.pewrc`'s
`hosts_default=`; it always needs a host named explicitly.

Anything after `--` runs as a single command with a TTY (`ssh -t`)
instead of a login shell — the interactive one-host case `run` can't
cover, since `run` captures output. `{}` is the hostname placeholder,
as with `run`. A command *without* `--` is an error rather than a guess.

`--dry-run`/`-n` prints the `ssh` command instead of running it — handy
for pasting somewhere else.

`shell` drops a `+suffix` from the username: `ansible_user=admin+ct`
connects as `admin`. MikroTik reads console options from that suffix
(`+c` no colors, `+t` no terminal detection, ...), which suit scripted
`run`s but make an interactive session worse. It applies to `--remote-user`
too, and only to `shell` — `run`, `copy`, `diff`, and `--where`'s fact
gathering still use the full name. Pass `--no-munge-username` to keep it.

## Dry run

`--dry-run`/`-n` is available on `run`, `copy`, `diff`, and `shell` (not `list`
or `facts` — both already just read and print, with nothing to preview;
neither ever changes anything). It prints the exact command(s) that would run on each host,
in the same layout your real output would use — respecting `--quiet`/
`--multiline` for `run` — but never touches the network and never
prompts, regardless of `--yes`:

```sh
$ pew run --hosts webservers --dry-run -- systemctl restart app
web1: ssh web1 systemctl restart app
web2: ssh web2 systemctl restart app

$ pew copy --hosts webservers --dry-run app.conf /etc/app/app.conf
web1: rsync app.conf web1:/etc/app/app.conf
web1: ssh web1 'chown deploy:deploy /etc/app/app.conf; chmod 640 /etc/app/app.conf'
```

`--parallel`, `--jobs`, `--continue-on-fail`, `--log-prefix`,
`--follow` and `--only-up` have nothing to do during a dry run and are silently ignored
— hosts are always previewed serially, in order, and nothing is written
to a log file.

## Confirm loop

`run`, `copy`, and `diff` all ask before acting on each host unless
`--yes`/`-Z` is given (or `--parallel` is used, which implies it):

```
web1: ssh web1 uptime ???
```

- `y` / Enter — do it (default)
- `n` — skip this host
- `q` — quit immediately
- `a` — do it, and don't ask again for the rest of this run
- `?` — show this help

## Exit codes

`0` if every host succeeded, `1` if any host failed (or, for `run`, if
the run was stopped early after a failure without `--continue-on-fail`).
With `--only-up`, hosts found down are skipped, not failed: only the
hosts that ran count, and `1` if none were up.
One summary line lists the hosts that failed. For `run`, each one
shows its exit status in parentheses, with the reason added for a
timeout. Failures aren't also reported one line per host:

```
pew: warning: 3/5 host(s) failed: foxtrot.example.com (255), grunt.example.com (255), sierra.example.com (124, timed out after 10.0s)
```

## What's deliberately different from the old `mew`

- Host/group config lives in Ansible inventory, not a hand-maintained,
  `require()`'d-as-Perl-code `.mewrc`.
- SSH/SCP only — no rsh, no PKIDO.
- `-n`/`-o` (new/old system groups) are gone; `-n` is reused here for
  `--dry-run` instead.
- No `eff`-version-check mode.
- Group/include/exclude selection is Ansible's own pattern language,
  not a bespoke reimplementation.
- `{}` is an explicit, unambiguous hostname placeholder instead of a
  bare configurable single-character token that could collide with the
  command text.
- Output is always captured and shown (buffered, not a live
  character-by-character stream) rather than connected straight to the
  terminal — simpler and safer, at the cost of not seeing partial output
  from a still-running long command until it finishes.
- No `sudo`/privilege-escalation handling in `copy`'s ownership fixup —
  it's best-effort as the SSH login user, consistent with everyone
  running as non-root now.
- `pew copy`'s default `SOURCE... DEST` (arbitrary destination) is new
  — the original `mew -c` only ever pushed to the identical path on the
  remote. That original behavior lives on here as `--same`.
- `--owner`/`--group`/`--mode` on `copy` are new, to make explicit what
  used to be implicit (and usually wrong, non-root) — mirroring
  whichever local user happened to run the command.
