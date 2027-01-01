#!/usr/bin/env bash
# Tests: --only-up/-u's pre-scan for run and copy - down hosts dropped
# with a reason (refused, auth, timeout) and a warning, not counted as
# failures; a host whose `true` fails (but not with ssh's 255) still up;
# every host down is an error; --up-timeout; skipped for --dry-run; on
# by default as pez, off again with --no-only-up; and the --pretty scan
# footer with its final line.
#
# One container under all the names, so ssh gives its own reasons: refused
# is a port nothing listens on, auth a user that doesn't exist, hang a port
# that accepts and then says nothing, and router a user whose login shell
# has no `true`. script(1) gives pew a pseudo-terminal for --pretty.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

CONTAINERS=()
LOCAL_TMP="/tmp/pew-only-up-test-$$"
FAKE_HOME="$LOCAL_TMP/fakehome"
BIN="$LOCAL_TMP/bin"
cleanup() {
    dt::cleanup "${CONTAINERS[@]}"
    rm -rf "$LOCAL_TMP"
}
trap cleanup EXIT
mkdir -p "$FAKE_HOME" "$BIN"
ln -s "$DT_PEW" "$BIN/pez"

dt::log "bringing up one ubuntu ssh container..."
UBUNTU="$(dt::up ubuntu-latest-ssh.toml)" || exit 1
CONTAINERS+=("$UBUNTU")

DT_INV="$(dt::generate_inventory)"
eval "$(dt::activate_cmd)"
HOST="$(dt::inventory_name "$UBUNTU" "$DT_INV")" || exit 1
IP="$(awk -v h="$HOST" '$1 == h { sub("ansible_host=", "", $2); print $2; exit }' "$DT_INV")"

# The router's login shell, and the port that never answers.
cat > "$LOCAL_TMP/setup.sh" <<'SETUP'
set -e
cat > /usr/local/bin/routersh <<'SHELL'
#!/bin/bash
# sshd runs `routersh -c <its ForceCommand>`; what was asked for is in
# $SSH_ORIGINAL_COMMAND.
[ "${SSH_ORIGINAL_COMMAND:-}" = true ] && { echo "bad command name true"; exit 1; }
exec /bin/bash "$@"
SHELL
chmod 755 /usr/local/bin/routersh
useradd -m -s /usr/local/bin/routersh router
install -d -m 700 -o router -g router /home/router/.ssh
install -m 600 -o router -g router /home/testuser/.ssh/authorized_keys /home/router/.ssh/
setsid python3 -c '
import socket, time
s = socket.create_server(("", 2222))
open("/tmp/listening", "w")
held = []
while True: held.append(s.accept())
' > /dev/null 2>&1 < /dev/null &
for _ in $(seq 50); do [ -e /tmp/listening ] && exit 0; sleep 0.1; done
echo "nothing listening on port 2222" >&2
exit 1
SETUP
dt::run_mailslot_script "$UBUNTU" "$LOCAL_TMP/setup.sh" || { dt::fail "container setup"; dt::summary; exit 1; }

INV="$LOCAL_TMP/inventory.ini"
cat > "$INV" <<INI
[lab]
good1.example.test
good2.example.test
router.example.test ansible_user=router
refused.example.test ansible_port=1
auth.example.test ansible_user=nobody-here
[slow]
good1.example.test
hang.example.test ansible_port=2222
[dead]
refused.example.test
auth.example.test

[all:vars]
ansible_host=$IP
$(sed '1,/:vars\]$/d' "$DT_INV")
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
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -u -- echo hi 2>&1)"; rc=$?
check "-u: exit 0 with hosts down" "$( [ $rc -eq 0 ] && echo yes || echo no)" "$out"
check "-u: warning names down hosts with reasons" \
    "$(has "$out" "warning: 2/5 host(s) down, skipped: auth.example.test (auth), refused.example.test (refused)")" "$out"
# Labels are padded to the up hosts only.
check "-u: up hosts ran" "$( [[ "$out" == *"good1.example.test : hi"* && "$out" == *"good2.example.test : hi"* ]] && echo yes || echo no)" "$out"
check "-u: a host whose true fails (not 255) is up" "$(has "$out" "router.example.test: hi")" "$out"
check "-u: down hosts never run the command" "$(lacks "$out" "refused.example.test :")" "$out"
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -u --debug -- echo hi 2>&1)"
check "-u: probes use BatchMode and ConnectTimeout" "$(has "$out" "ssh -o BatchMode=yes -o ConnectTimeout=10 ")" "$out"

# --- failures among up hosts still count, against the up total ---
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -X -u -- 'test {} != good1.example.test' 2>&1)"; rc=$?
check "-u: a real failure still exits 1" "$( [ $rc -eq 1 ] && echo yes || echo no)" "$out"
check "-u: failure summary counts only up hosts" "$(has "$out" "1/3 host(s) failed: good1.example.test (1)")" "$out"

# --- every host down ---
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" dead -Z -u -- echo hi 2>&1)"; rc=$?
check "-u: all down is an error" "$( [ $rc -eq 1 ] && [[ "$out" == *"error: --only-up: no hosts up (2 probed): auth.example.test (auth)"* ]] && echo yes || echo no)" "$out"

# --- --up-timeout ---
start=$(date +%s.%N)
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" slow -Z -u --up-timeout 2 -- echo hi 2>&1)"; rc=$?
took=$(echo "$(date +%s.%N) - $start" | bc)
check "--up-timeout: hung host is down (timeout)" "$(has "$out" "hang.example.test (timeout)")" "$out"
check "--up-timeout 2 doesn't wait for the default 10s" "$( (( $(echo "$took < 9" | bc) ))&& echo yes || echo no)" "took ${took}s: $out"
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -u --up-timeout 0 -- true 2>&1)"; rc=$?
check "--up-timeout 0 is rejected" "$( [ $rc -eq 1 ] && [[ "$out" == *"must be more than 0"* ]] && echo yes || echo no)" "$out"

# --- dry run, -v ---
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -n -u -v -- echo hi 2>&1)"
check "--dry-run skips the pre-scan" "$( [[ "$out" == *"no pre-scan for --dry-run"* && "$out" == *"refused.example.test"*"echo hi"* ]] && echo yes || echo no)" "$out"
out="$(HOME="$FAKE_HOME" "$DT_PEW" run -i "$INV" lab -Z -u -v -- echo hi 2>&1)"
check "-v reports the up count" "$(has "$out" "--only-up: 3/5 host(s) up in")" "$out"

# --- copy -u ---
echo data > "$LOCAL_TMP/src.txt"
out="$(HOME="$FAKE_HOME" "$DT_PEW" copy -i "$INV" lab -Z -u "$LOCAL_TMP/src.txt" dst.txt 2>&1)"; rc=$?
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
