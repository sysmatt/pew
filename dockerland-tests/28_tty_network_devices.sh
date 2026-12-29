#!/usr/bin/env bash
# Tests: the soft tty defaults (the pez alias, ~/.pewrc's tty=yes) skip
# network devices (ansible_connection network_cli/httpapi/netconf). They
# have no POSIX shell for the stty/export prefix, and RouterOS hangs on it.
# Ordinary hosts in the same run keep their tty, and so do hosts with
# ansible_connection=local. An explicit -T applies to every host.
#
# No containers needed: --dry-run prints each host's ssh command.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

LOCAL_TMP="/tmp/pew-tty-network-test-$$"
FAKE_HOME="$LOCAL_TMP/fakehome"
BIN="$LOCAL_TMP/bin"
trap 'rm -rf "$LOCAL_TMP"' EXIT
mkdir -p "$FAKE_HOME" "$BIN"
ln -s "$DT_PEW" "$BIN/pez"

INV="$LOCAL_TMP/inventory.ini"
cat > "$INV" <<'INI'
[cli]
long.example.test ansible_connection=ansible.netcommon.network_cli
short.example.test ansible_connection=network_cli
templated.example.test ansible_connection="{{ 'network' ~ '_cli' }}"

[cli:vars]
# network_cli doesn't render a host's variables without it
ansible_network_os=community.routeros.routeros

[others]
httpapi.example.test ansible_connection=ansible.netcommon.httpapi
netconf.example.test ansible_connection=ansible.netcommon.netconf
local.example.test ansible_connection=local
plain.example.test
INI
DEVICES=(long short templated httpapi netconf)
SHELLS=(local plain)

# stdout has to be a terminal for the soft defaults to apply.
on_tty() {
    HOME="$FAKE_HOME" script -qec "stty cols 200; $(printf '%q ' "$@")" /dev/null | tr -d '\r'
}

# expect <label> <output> <tty|no-tty> <host>...
expect() {
    local label="$1" out="$2" want="$3" host line got
    shift 3
    if grep -q "could not render" <<< "$out"; then
        dt::fail "$label: connection variables didn't render: $(grep -m1 "could not render" <<< "$out")"
        return
    fi
    for host in "$@"; do
        line="$(grep -F "@$host.example.test" <<< "$out")"
        if [ -z "$line" ]; then
            dt::fail "$label: no command for $host: $out"
            continue
        fi
        got=no-tty
        [[ "$line" == *" -tt "* && "$line" == *"stty -onlcr"* ]] && got=tty
        [[ "$got" == no-tty && "$line" == *stty* ]] && got="stty without -tt"
        if [ "$got" = "$want" ]; then
            dt::pass "$label: $host gets $want"
        else
            dt::fail "$label: $host wanted $want, got $got: $line"
        fi
    done
}

ARGS=(-i "$INV" -U admin --dry-run --yes --no-color all -- ':put hello')

out="$(on_tty "$BIN/pez" --no-only-up "${ARGS[@]}")"
expect "pez" "$out" no-tty "${DEVICES[@]}"
expect "pez" "$out" tty "${SHELLS[@]}"

out="$(on_tty "$BIN/pez" --no-only-up -T "${ARGS[@]}")"
expect "pez -T" "$out" tty "${DEVICES[@]}" "${SHELLS[@]}"

echo "tty=yes" > "$FAKE_HOME/.pewrc"
out="$(on_tty "$DT_PEW" run "${ARGS[@]}")"
expect "~/.pewrc tty=yes" "$out" no-tty "${DEVICES[@]}"
expect "~/.pewrc tty=yes" "$out" tty "${SHELLS[@]}"

dt::summary
