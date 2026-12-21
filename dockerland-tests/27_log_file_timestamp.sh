#!/usr/bin/env bash
# Tests: --file-timestamp/-F names --log-prefix files PREFIX.YYYYMMDDHHMMSS.host
# with one stamp shared by every file of a run (run and copy); separate runs
# get separate stamps; --verbose reports the stamp; -F is quietly accepted with
# -Y; -F without --log-prefix is an error.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

CONTAINERS=()
LOGDIR="$(mktemp -d)"
LOGPREFIX="$LOGDIR/out"
LOCAL_TMP="$(mktemp -d)"
cleanup() {
    dt::cleanup "${CONTAINERS[@]}"
    rm -rf "$LOGDIR" "$LOCAL_TMP"
}
trap cleanup EXIT

dt::log "bringing up two ubuntu ssh containers..."
for i in 1 2; do
    c="$(dt::up ubuntu-latest-ssh.toml)" || exit 1
    CONTAINERS+=("$c")
done

INV="$(dt::generate_inventory)"
eval "$(dt::activate_cmd)"
IARGS=(-i "$INV" -U testuser --hosts ubuntu_latest_ssh --yes)

# Distinct stamps among files in $LOGDIR, printed one per line.
stamps() { ls "$LOGDIR" | sed -nE 's/^out\.([0-9]{14})\..+$/\1/p' | sort -u; }

# --- -F: PREFIX.STAMP.host, one stamp shared by both hosts' files ---
"$DT_PEW" run "${IARGS[@]}" --parallel -y "$LOGPREFIX" -F -- echo hi >/dev/null
nfiles=$(ls "$LOGDIR" | grep -cE '^out\.[0-9]{14}\.pew-ubuntu-latest-ssh-[a-z]+$')
if [ "$nfiles" -eq 2 ] && [ "$(stamps | wc -l)" -eq 1 ]; then
    dt::pass "-F writes PREFIX.YYYYMMDDHHMMSS.host, same stamp on every host's file"
else
    dt::fail "-F naming/shared stamp: files: $(ls "$LOGDIR" | tr '\n' ' ')"
fi
first="$(ls "$LOGDIR" | head -1)"
if [ "$(cat "$LOGDIR/$first")" = "hi" ]; then
    dt::pass "-F file holds the host's output"
else
    dt::fail "-F file content: $(cat "$LOGDIR/$first" 2>&1)"
fi

# --- a second run gets its own stamp (sleep past the 1s resolution) ---
sleep 1.1
"$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" --file-timestamp -- echo again >/dev/null
if [ "$(stamps | wc -l)" -eq 2 ] && [ "$(ls "$LOGDIR" | wc -l)" -eq 4 ]; then
    dt::pass "a second -F run writes new files under its own stamp"
else
    dt::fail "second -F run: files: $(ls "$LOGDIR" | tr '\n' ' ')"
fi

# --- --follow and copy honor -F too; --verbose reports the stamp ---
rm -f "$LOGDIR"/*
"$DT_PEW" run "${IARGS[@]}" --parallel --follow -y "$LOGPREFIX" -F -- echo f >/dev/null
if [ "$(ls "$LOGDIR" | wc -l)" -eq 2 ] && [ "$(stamps | wc -l)" -eq 1 ]; then
    dt::pass "-F with --follow --parallel shares one stamp"
else
    dt::fail "-F --follow: files: $(ls "$LOGDIR" | tr '\n' ' ')"
fi
rm -f "$LOGDIR"/*
echo payload > "$LOCAL_TMP/f.txt"
err="$("$DT_PEW" copy "${IARGS[@]}" --verbose -y "$LOGPREFIX" -F "$LOCAL_TMP/f.txt" /tmp/fstamp-f.txt 2>&1 >/dev/null)"
stamp="$(stamps)"
if [ "$(ls "$LOGDIR" | wc -l)" -eq 2 ] && [ "$(echo "$stamp" | wc -l)" -eq 1 ]; then
    dt::pass "copy -F writes one stamped file per host"
else
    dt::fail "copy -F: files: $(ls "$LOGDIR" | tr '\n' ' ')"
fi
if [ -n "$stamp" ] && echo "$err" | grep -q "$stamp"; then
    dt::pass "--verbose reports the file timestamp"
else
    dt::fail "--verbose didn't mention stamp '$stamp': $err"
fi

# --- quiet by default: no stamp line without --verbose ---
rm -f "$LOGDIR"/*
err="$("$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -F -- true 2>&1 >/dev/null)"
if ! echo "$err" | grep -qE '[0-9]{14}'; then
    dt::pass "no stamp message without --verbose"
else
    dt::fail "unexpected stamp output without --verbose: $err"
fi

# --- -F with -Y is quietly accepted ---
rm -f "$LOGDIR"/*
if "$DT_PEW" run "${IARGS[@]}" -y "$LOGPREFIX" -F -Y -- echo y >/dev/null 2>&1 \
        && [ "$(ls "$LOGDIR" | wc -l)" -eq 2 ]; then
    dt::pass "-F with -Y is accepted"
else
    dt::fail "-F -Y: files: $(ls "$LOGDIR" | tr '\n' ' ')"
fi

# --- -F without --log-prefix is an error ---
if out="$("$DT_PEW" run "${IARGS[@]}" -F -- true 2>&1)"; then
    dt::fail "-F without --log-prefix should error"
elif echo "$out" | grep -q "needs --log-prefix"; then
    dt::pass "-F without --log-prefix is an error"
else
    dt::fail "-F without --log-prefix: unexpected message: $out"
fi

dt::summary
