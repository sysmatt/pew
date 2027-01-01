#!/usr/bin/env bash
# Tests: run --agent DIR - a folder per run with one file per host and
# SUMMARY (exit codes, down, skipped, not run, interrupted, unfinished);
# no remote tty and NO_COLOR, also as pez on a terminal, where pew's own
# colors stay; nothing in front of a network device's command; runs in the
# same second; refused combinations; --dry-run saves nothing.
#
# Two containers. The "down" host is the first one's address with a port
# nothing listens on; the network device only gets a --dry-run.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

CONTAINERS=()
LOCAL_TMP="/tmp/pew-agent-test-$$"
FAKE_HOME="$LOCAL_TMP/fakehome"
BIN="$LOCAL_TMP/bin"
D="$LOCAL_TMP/new/results"
cleanup() {
    dt::cleanup "${CONTAINERS[@]}"
    rm -rf "$LOCAL_TMP"
}
trap cleanup EXIT
mkdir -p "$FAKE_HOME" "$BIN"
ln -s "$DT_PEW" "$BIN/pez"
unset NO_COLOR COLUMNS

dt::log "bringing up two ubuntu ssh containers..."
for i in 1 2; do
    c="$(dt::up ubuntu-latest-ssh.toml)" || exit 1
    CONTAINERS+=("$c")
done

DT_INV="$(dt::generate_inventory)"
eval "$(dt::activate_cmd)"
WEB1="$(dt::inventory_name "${CONTAINERS[0]}" "$DT_INV")" || exit 1
WEB2="$(dt::inventory_name "${CONTAINERS[1]}" "$DT_INV")" || exit 1
WEB1_IP="$(awk -v h="$WEB1" '$1 == h { sub("ansible_host=", "", $2); print $2; exit }' "$DT_INV")"

INV="$LOCAL_TMP/inventory.ini"
cat "$DT_INV" - > "$INV" <<INI

[web]
$WEB1
$WEB2
down.example.test ansible_host=$WEB1_IP ansible_port=1
[net]
router.example.test ansible_connection=ansible.netcommon.network_cli ansible_network_os=community.routeros.routeros
INI

PEW=(env HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" -U testuser)
PEZ=(env HOME="$FAKE_HOME" "$BIN/pez" -i "$INV" -U testuser)

on_tty() { script -qec "$(printf '%q ' "$@")" /dev/null </dev/null | tr -d '\r'; }
check() {  # <label> <evidence if it fails> <test command...>
    local label="$1" seen="$2"; shift 2
    if "$@"; then dt::pass "$label"; else dt::fail "$label: got: $(tail -c 600 <<< "$seen" | cat -v)"; fi
}
has() { [[ "$1" == *"$2"* ]]; }
lacks() { [[ "$1" != *"$2"* ]]; }
fresh() { rm -rf "$D"; }
folder() { ls -d "$D"/* | tail -1; }
# SUMMARY with its runs of spaces squeezed.
summary() { tr -s ' ' < "$(folder)/SUMMARY"; }

# Checked further down; it takes 8s, so it runs next to the rest.
timeout 20 script -qec "$(printf '%q ' "${PEW[@]}" "$WEB1" --yes --agent "$LOCAL_TMP/keyboard" -- cat)" \
    /dev/null < <(sleep 8) > /dev/null &
KEYBOARD=$!

# --- pez on a terminal: plain files, colored screen ---
out="$(on_tty "${PEZ[@]}" web --agent "$D" -- \
    "tty; echo color=\${NO_COLOR-unset} cols=\$COLUMNS; [ {} != $WEB2 ]")"
F="$(folder)"; S="$(summary)"
check "the folder is named after the time" "$F" grep -qE '/[0-9]{14}$' <<< "$F"
want="$(printf '%s\n' SUMMARY "$WEB1" "$WEB2" | LC_ALL=C sort)"
check "one file per host that ran, and SUMMARY" "$(ls -A "$F")" [ "$(ls -A "$F" | LC_ALL=C sort)" = "$want" ]
check "no tty, NO_COLOR and a width for the command" "$(cat "$F/$WEB1")" \
    [ "$(cat "$F/$WEB1")" = $'not a tty\ncolor=1 cols=200' ]
check "no escape codes in any file" "$(cat "$F"/*)" lacks "$(cat "$F"/*)" $'\e'
check "pew's own colors stay on the screen" "$out" has "$out" $'\e[32m'"$WEB1"
check "the last message says where it is" "$out" has "$(tail -1 <<< "$out")" "$F"
check "SUMMARY: ok" "$S" has "$S" "$WEB1 ok exit 0"
check "SUMMARY: failed, with the exit code" "$S" has "$S" "$WEB2 failed exit 1"
check "SUMMARY: down, with the reason" "$S" has "$S" "down.example.test down refused"
check "SUMMARY: finished, with counts" "$S" has "$S" "state: finished
hosts: 1 ok, 1 failed, 1 down"
check "SUMMARY: the command as typed" "$S" has "$S" 'command: tty; echo color=${NO_COLOR-unset}'
check "only the owner can open the folder" "$(stat -c %a "$F")" [ "$(stat -c %a "$F")" = 700 ]

# --- serial: stopped at a failure, skipped at the prompt ---
fresh
"${PEW[@]}" web --yes --agent "$D" -- 'exit 7' > /dev/null 2>&1
S="$(summary)"
check "hosts after a failure are 'not run'" "$S" has "$S" "1 failed, 2 not run"
fresh
printf 'n\ny\nn\n' | "${PEW[@]}" web --agent "$D" -- true > /dev/null 2>&1
S="$(summary)"
check "a host skipped at the prompt is 'skipped'" "$S" has "$S" "2 skipped"

# --- --follow, serial and parallel; a timeout ---
for extra in "" --parallel; do
    fresh
    # shellcheck disable=SC2086
    "${PEW[@]}" "$WEB1,$WEB2" --yes -f $extra --agent "$D" -- 'echo on {}' > /dev/null 2>&1
    out="$(cat "$(folder)/$WEB2")"; S="$(summary)"
    check "--follow $extra saves the output" "$out" [ "$out" = "on $WEB2" ]
    check "--follow $extra has a SUMMARY" "$S" has "$S" "hosts: 2 ok"
done
fresh
"${PEW[@]}" "$WEB1" --yes --timeout 2 --agent "$D" -- sleep 15 > /dev/null 2>&1
S="$(summary)"
check "a timeout is a failure, with the reason" "$S" has "$S" "$WEB1 failed exit 124, timed out after 2"

# --- every host down ---
fresh
"${PEW[@]}" down.example.test --yes -u --agent "$D" -- true > /dev/null 2>&1
S="$(summary)"
check "every host down still has a SUMMARY" "$S" has "$S" "hosts: 1 down"

# --- Ctrl-C and a killed pew: the first host is done, the second still busy ---
for sig in INT KILL; do
    fresh
    # setsid: a process group of its own, for a Ctrl-C that reaches ssh too.
    # python: a background job ignores SIGINT, and pew would inherit that.
    setsid python3 -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
        "${PEW[@]}" "$WEB1,$WEB2" --parallel --yes --agent "$D" -- "[ {} = $WEB1 ] || sleep 20" > /dev/null 2>&1 &
    pid=$!
    for _ in $(seq 100); do
        grep -q "1 ok, 1 running" "$D"/*/SUMMARY 2>/dev/null && break
        sleep 0.1
    done
    sleep 0.3
    S="$(summary)"
    check "SUMMARY is 'unfinished' while it runs" "$S" has "$S" "state: unfinished"
    kill -s "$sig" -- "-$pid"; wait "$pid" 2>/dev/null
    S="$(summary)"
    if [ "$sig" = INT ]; then
        check "Ctrl-C: interrupted, what's done is kept" "$S" has "$S" "state: interrupted
hosts: 1 ok, 1 interrupted"
    else
        check "a killed pew leaves 'unfinished'" "$S" has "$S" "state: unfinished"
    fi
done

# --- runs in the same second don't share a folder ---
fresh
pids=()
for _ in 1 2 3 4 5 6; do
    "${PEW[@]}" "$WEB1" --yes --agent "$D" -- echo hi > /dev/null 2>&1 &
    pids+=($!)
done
wait "${pids[@]}"
check "six runs at once: six folders" "$(ls "$D")" [ "$(ls "$D" | wc -l)" -eq 6 ]

# --- stdin: a pipe gets through, a terminal doesn't ---
fresh
echo piped | "${PEW[@]}" "$WEB1" --yes --agent "$D" -- cat > /dev/null 2>&1
out="$(cat "$(folder)/$WEB1")"
check "a pipe reaches the command" "$out" [ "$out" = piped ]
wait "$KEYBOARD"
S="$(tr -s ' ' < "$LOCAL_TMP"/keyboard/*/SUMMARY)"
check "the keyboard doesn't" "$S" has "$S" "$WEB1 ok exit 0"

# --- refused, and --dry-run ---
fresh
for bad in "-y x" "-y x -F" "-y x -Y" -Y -F --append --tty; do
    # shellcheck disable=SC2086
    out="$("${PEW[@]}" web --yes $bad --agent "$D" -- true 2>&1)"
    check "refuses --agent with $bad" "$out" has "$out" "--agent can't be combined with"
done
out="$("${PEW[@]}" web --yes --agent "" -- true 2>&1)"
check "refuses an empty DIR" "$out" has "$out" "--agent needs a directory"
touch "$LOCAL_TMP/file"
out="$("${PEW[@]}" web --yes --agent "$LOCAL_TMP/file" -- true 2>&1)"
check "says so when it can't write there" "$out" has "$out" "error: --agent: can't write to"
out="$("${PEW[@]}" web --yes -n --agent "$D" -- uptime 2>&1)"
check "--dry-run shows the real command" "$out" has "$out" "export NO_COLOR=1 COLUMNS=200;"
out="$("${PEW[@]}" net --yes -n --agent "$D" -- ':put hello' 2>&1)"
check "a network device's command is shown" "$out" has "$out" ":put hello"
check "a network device gets the command alone" "$out" lacks "$out" "NO_COLOR"
check "none of these saved anything" "$(ls "$D" 2>&1)" [ ! -e "$D" ]

dt::summary
