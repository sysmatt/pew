#!/usr/bin/env bash
# Tests: --log-prefix appends by default (and with explicit --append);
# --no-append/-Y overwrites PREFIX.hostname on run (buffered, --follow
# serial, --follow --parallel) and copy; only hosts that run are touched;
# -Y without --log-prefix and -Y with --append are errors.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

CONTAINERS=()
LOGPREFIX="/tmp/pew-noappend-test-$$"
LOCAL_TMP="$(mktemp -d)"
cleanup() {
    dt::cleanup "${CONTAINERS[@]}"
    rm -f "${LOGPREFIX}".*
    rm -rf "$LOCAL_TMP"
}
trap cleanup EXIT

dt::log "bringing up one ubuntu ssh container..."
UBUNTU="$(dt::up ubuntu-latest-ssh.toml)" || exit 1
CONTAINERS+=("$UBUNTU")

INV="$(dt::generate_inventory)"
eval "$(dt::activate_cmd)"
IARGS=(-i "$INV" -U testuser --hosts ubuntu_latest_ssh --yes)

logfile() { ls "${LOGPREFIX}".pew-* 2>/dev/null | head -1; }
nlines() { wc -l < "$(logfile)"; }

# --- default: second run appends ---
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -- echo one >/dev/null
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -- echo two >/dev/null
if [ "$(cat "$(logfile)")" = $'one\ntwo' ]; then
    dt::pass "--log-prefix appends to an existing file by default"
else
    dt::fail "default append: got: $(cat "$(logfile)" 2>&1)"
fi

# --- explicit --append matches the default ---
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" --append -- echo three >/dev/null
if [ "$(nlines)" -eq 3 ]; then
    dt::pass "--append appends"
else
    dt::fail "--append: got: $(cat "$(logfile)" 2>&1)"
fi

# --- -Y overwrites (buffered run) ---
echo stale > "${LOGPREFIX}.ghost"
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -Y -- echo fresh >/dev/null
if [ "$(cat "$(logfile)")" = "fresh" ]; then
    dt::pass "-Y overwrites PREFIX.hostname (buffered run)"
else
    dt::fail "-Y buffered: got: $(cat "$(logfile)" 2>&1)"
fi
if [ "$(cat "${LOGPREFIX}.ghost")" = "stale" ]; then
    dt::pass "-Y leaves files of hosts that didn't run untouched"
else
    dt::fail "-Y touched a non-matched host's file"
fi

# --- --no-append with --follow, serial and parallel ---
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -- echo pad >/dev/null
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" --no-append --follow -- 'echo a; echo b' >/dev/null
if [ "$(cat "$(logfile)")" = $'a\nb' ]; then
    dt::pass "--no-append overwrites with --follow (serial), keeping every streamed line"
else
    dt::fail "--no-append --follow serial: got: $(cat "$(logfile)" 2>&1)"
fi
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -Y --follow --parallel -- echo par >/dev/null
if [ "$(cat "$(logfile)")" = "par" ]; then
    dt::pass "-Y overwrites with --follow --parallel"
else
    dt::fail "-Y --follow --parallel: got: $(cat "$(logfile)" 2>&1)"
fi

# --- copy -Y overwrites ---
echo payload > "$LOCAL_TMP/f.txt"
echo pad >> "$(logfile)"
"$DT_PEW" copy "${IARGS[@]}" -y "$LOGPREFIX" -Y "$LOCAL_TMP/f.txt" /tmp/noappend-f.txt >/dev/null 2>&1
if [ "$(nlines)" -eq 1 ] && grep -q "^copied" "$(logfile)"; then
    dt::pass "copy -Y overwrites PREFIX.hostname"
else
    dt::fail "copy -Y: got: $(cat "$(logfile)" 2>&1)"
fi

# --- errors: -Y without -y, and -Y with --append ---
if out="$("$DT_PEW" run "${IARGS[@]}" -Y -- true 2>&1)"; then
    dt::fail "-Y without --log-prefix should error"
elif echo "$out" | grep -q "needs --log-prefix"; then
    dt::pass "-Y without --log-prefix is an error"
else
    dt::fail "-Y without --log-prefix: unexpected message: $out"
fi
if "$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -Y --append -- true >/dev/null 2>&1; then
    dt::fail "-Y with --append should error"
else
    dt::pass "-Y and --append are mutually exclusive"
fi

dt::summary
