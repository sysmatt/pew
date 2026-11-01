#!/usr/bin/env bash
# Tests: --only-up/-u's pre-scan for run and copy - down hosts dropped
# with a reason (refused, auth, timeout) and a warning, not counted as
# failures; a host whose `true` fails (but not with ssh's 255) still up;
# every host down is an error; --up-timeout; skipped for --dry-run; on
# by default as pez, off again with --no-only-up; and the --pretty scan
# footer with its final line.
#
# No containers needed: a fake ssh on PATH runs each "remote" command
# locally and plays the down hosts itself, and script(1) gives pew a
# pseudo-terminal for the --pretty checks.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

LOCAL_TMP="/tmp/pew-only-up-test-$$"
FAKE_HOME="$LOCAL_TMP/fakehome"
BIN="$LOCAL_TMP/bin"
trap 'rm -rf "$LOCAL_TMP"' EXIT
mkdir -p "$FAKE_HOME" "$BIN"
ln -s "$DT_PEW" "$BIN/pez"

cat > "$BIN/ssh" <<'SSH'
#!/bin/bash
# Skip ssh options (logging the -o ones), take the first non-option as
# the host, run the rest.
while [ $# -gt 0 ]; do
    case "$1" in
        -o) echo "$2" >> "${FAKE_SSH_LOG:-/dev/null}"; shift 2;;
        -p|-l|-i|-F) shift 2;; -*) shift;; *) host="${1#*@}"; shift; break;;
    esac
done
case "$host" in
    refused.example.test)
        echo "ssh: connect to host refused.example.test port 22: Connection refused" >&2; exit 255;;
    auth.example.test)
        echo "me@auth.example.test: Permission denied (publickey)." >&2; exit 255;;
    hang.example.test) exec sleep 30;;
    router.example.test) [ "$*" = true ] && { echo "bad command name true"; exit 1; };;
esac
sleep 0.3
eval "$*"
SSH
chmod +x "$BIN/ssh"
export PATH="$BIN:$PATH"

INV="$LOCAL_TMP/inventory.ini"
cat > "$INV" <<'INI'
[lab]
good1.example.test
good2.example.test
router.example.test
refused.example.test
auth.example.test
[slow]
good1.example.test
hang.example.test
[dead]
refused.example.test
auth.example.test
INI

on_tty() {
    script -qec "$(printf '%q ' "$@")" /dev/null | tr -d '\r'
}
HIDE=$'\e[?25l'

check() {
    local label="$1" ok="$2" out="$3"
    if [ "$ok" = yes ]; then dt::pass "$label"; else dt::fail "$label: got (tail): $(echo "$out" | tail -c 600 | cat -v)"; fi
}
has() { [[ "$1" == *"$2"* ]] && echo yes || echo no; }
lacks() { [[ "$1" != *"$2"* ]] && echo yes || echo no; }
plain() { sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' <<< "$1"; }

# --- run -u: down hosts dropped with reasons, the rest run, exit 0 ---
export FAKE_SSH_LOG="$LOCAL_TMP/ssh-opts.log"
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -u -- echo hi 2>&1)"; rc=$?
unset FAKE_SSH_LOG
check "-u: exit 0 with hosts down" "$( [ $rc -eq 0 ] && echo yes || echo no)" "$out"
check "-u: warning names down hosts with reasons" \
    "$(has "$out" "warning: 2/5 host(s) down, skipped: auth.example.test (auth), refused.example.test (refused)")" "$out"
# Labels are padded to the up hosts only.
check "-u: up hosts ran" "$( [[ "$out" == *"good1.example.test : hi"* && "$out" == *"good2.example.test : hi"* ]] && echo yes || echo no)" "$out"
check "-u: a host whose true fails (not 255) is up" "$(has "$out" "router.example.test: hi")" "$out"
check "-u: down hosts never run the command" "$(lacks "$out" "refused.example.test :")" "$out"
check "-u: probes use BatchMode and ConnectTimeout" \
    "$(grep -q BatchMode=yes "$LOCAL_TMP/ssh-opts.log" && grep -q ConnectTimeout=10 "$LOCAL_TMP/ssh-opts.log" && echo yes || echo no)" \
    "$(cat "$LOCAL_TMP/ssh-opts.log")"

# --- failures among up hosts still count, against the up total ---
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -X -u -- 'test {} != good1.example.test' 2>&1)"; rc=$?
check "-u: a real failure still exits 1" "$( [ $rc -eq 1 ] && echo yes || echo no)" "$out"
check "-u: failure summary counts only up hosts" "$(has "$out" "1/3 host(s) failed: good1.example.test (1)")" "$out"

# --- every host down ---
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" dead -Z -u -- echo hi 2>&1)"; rc=$?
check "-u: all down is an error" "$( [ $rc -eq 1 ] && [[ "$out" == *"error: --only-up: no hosts up (2 probed): auth.example.test (auth)"* ]] && echo yes || echo no)" "$out"

# --- --up-timeout ---
start=$(date +%s.%N)
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" slow -Z -u --up-timeout 1 -- echo hi 2>&1)"; rc=$?
took=$(echo "$(date +%s.%N) - $start" | bc)
check "--up-timeout: hung host is down (timeout)" "$(has "$out" "hang.example.test (timeout)")" "$out"
check "--up-timeout 1 doesn't wait for the 30s hang" "$( (( $(echo "$took < 8" | bc) )) && echo yes || echo no)" "took ${took}s: $out"
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -u --up-timeout 0 -- true 2>&1)"; rc=$?
check "--up-timeout 0 is rejected" "$( [ $rc -eq 1 ] && [[ "$out" == *"must be more than 0"* ]] && echo yes || echo no)" "$out"

# --- dry run, -v ---
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -n -u -v -- echo hi 2>&1)"
check "--dry-run skips the pre-scan" "$( [[ "$out" == *"no pre-scan for --dry-run"* && "$out" == *"refused.example.test"*"echo hi"* ]] && echo yes || echo no)" "$out"
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -u -v -- echo hi 2>&1)"
check "-v reports the up count" "$(has "$out" "--only-up: 3/5 host(s) up in")" "$out"

# --- copy -u ---
echo data > "$LOCAL_TMP/src.txt"
out="$(HOME="$FAKE_HOME" "$DT_PEW" copy -i "$INV" lab -Z -u "$LOCAL_TMP/src.txt" "$LOCAL_TMP/dst.txt" 2>&1)"; rc=$?
check "copy -u: skips down hosts, exit 0" "$( [ $rc -eq 0 ] && [[ "$out" == *"2/5 host(s) down"* && "$out" == *"good1.example.test"*"copied"* ]] && echo yes || echo no)" "$out"

# --- pez: on by default, --no-only-up turns it off ---
out="$(HOME="$FAKE_HOME" "$BIN/pez" -i "$INV" lab echo hi 2>&1)"; rc=$?
check "pez pre-scans by default" "$( [ $rc -eq 0 ] && [[ "$out" == *"pez: warning: 2/5 host(s) down"* ]] && echo yes || echo no)" "$out"
out="$(HOME="$FAKE_HOME" "$BIN/pez" -i "$INV" lab --no-only-up echo hi 2>&1)"; rc=$?
check "pez --no-only-up runs every host" "$( [ $rc -eq 1 ] && [[ "$out" == *"2/5 host(s) failed"* ]] && echo yes || echo no)" "$out"

# --- --pretty: the scan's own footer and final line, then the run's ---
out="$(HOME="$FAKE_HOME" on_tty "$DT_PEW" run -i "$INV" lab -P -u --pretty -- echo hi)"
p="$(plain "$out")"
check "--pretty scan footer shows probing" "$(has "$p" "probing")" "$out"
check "--pretty scan final line lists the down hosts" \
    "$(has "$p" "pew: pre-scan done in")" "$out"
check "--pretty scan final line: 3 up, 2 down with reasons" \
    "$( [[ "$p" == *"3 up"*"2 down: auth.example.test (auth), refused.example.test (refused)"* ]] && echo yes || echo no)" "$out"
check "--pretty: no separate warning line" "$(lacks "$p" "warning:")" "$out"
check "--pretty: then the run's footer and final line" "$( [[ "$p" == *"pre-scan done in"*"pew: done in"*"3 ok"* ]] && echo yes || echo no)" "$out"
check "--pretty: cursor hidden" "$(has "$out" "$HIDE")" "$out"

dt::summary
