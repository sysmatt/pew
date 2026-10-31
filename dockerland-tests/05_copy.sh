#!/usr/bin/env bash
# Tests: pew copy - basic single-file copy, multiple sources into a
# directory dest (with and without a trailing '/'), a single file into an
# existing directory (chmod/chown on the file, not the dir), --same
# (absolute-path push, and onto a path that's a directory on the host,
# which is warned about), --owner/--group/--mode overrides, and the
# fs.protected_regular regression test: rsync-based copy (atomic temp-file
# + rename) succeeding where a plain scp overwrite of a pre-existing,
# other-owned file in a sticky world-writable directory is blocked by the
# kernel's fs.protected_regular hardening.
set -u  # NOT pipefail: echo "$x" | grep -q early-exits on a match, SIGPIPE-killing echo,
        # which pipefail then reports as pipeline failure even though grep matched.
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

CONTAINERS=()
LOCAL_TMP="/tmp/pew-copy-test-$$"
cleanup() {
    dt::cleanup "${CONTAINERS[@]}"
    rm -rf "$LOCAL_TMP"
}
trap cleanup EXIT
mkdir -p "$LOCAL_TMP"

dt::log "bringing up one ubuntu ssh container..."
UBUNTU="$(dt::up ubuntu-latest-ssh.toml)" || exit 1
CONTAINERS+=("$UBUNTU")

INV="$(dt::generate_inventory)"
eval "$(dt::activate_cmd)"
IARGS=(-i "$INV" -U testuser --hosts ubuntu_latest_ssh --yes)
IARGS_ROOT=(-i "$INV" --root --hosts ubuntu_latest_ssh --yes)

dt::exec "$UBUNTU" bash -c 'mkdir -p /tmp/copytest && chown testuser:testuser /tmp/copytest' >/dev/null

# --- basic single-file copy ---
echo "hello from pew copy" > "$LOCAL_TMP/basic.txt"
chmod 640 "$LOCAL_TMP/basic.txt"
"$DT_PEW" copy "${IARGS[@]}" "$LOCAL_TMP/basic.txt" /tmp/copytest/basic.txt >/dev/null
remote_content="$(dt::exec "$UBUNTU" cat /tmp/copytest/basic.txt 2>&1 | grep -v 'Output logged')"
if [ "$remote_content" = "hello from pew copy" ]; then
    dt::pass "basic single-file copy: content matches"
else
    dt::fail "basic copy: expected 'hello from pew copy', got: $remote_content"
fi
remote_mode="$(dt::exec "$UBUNTU" stat -c '%a' /tmp/copytest/basic.txt 2>&1 | grep -v 'Output logged')"
if [ "$remote_mode" = "640" ]; then
    dt::pass "basic copy mirrors local file mode (640)"
else
    dt::fail "basic copy mode: expected 640, got: $remote_mode"
fi

# --- multiple sources into a directory dest ---
echo "file-a" > "$LOCAL_TMP/a.txt"
echo "file-b" > "$LOCAL_TMP/b.txt"
"$DT_PEW" copy "${IARGS[@]}" "$LOCAL_TMP/a.txt" "$LOCAL_TMP/b.txt" /tmp/copytest/ >/dev/null
a="$(dt::exec "$UBUNTU" cat /tmp/copytest/a.txt 2>&1 | grep -v 'Output logged')"
b="$(dt::exec "$UBUNTU" cat /tmp/copytest/b.txt 2>&1 | grep -v 'Output logged')"
if [ "$a" = "file-a" ] && [ "$b" = "file-b" ]; then
    dt::pass "multiple sources land correctly in directory dest"
else
    dt::fail "multi-source copy: got a='$a' b='$b'"
fi

# --- DEST an existing directory without a trailing '/': the file goes
# inside it (as rsync/cp do), and chown/chmod apply to that file, never to
# the directory itself ---
dt::exec "$UBUNTU" bash -c 'mkdir -p /tmp/copytest/intodir && chown testuser:testuser /tmp/copytest/intodir && chmod 750 /tmp/copytest/intodir' >/dev/null
echo "into-dir" > "$LOCAL_TMP/into.txt"
chmod 640 "$LOCAL_TMP/into.txt"
"$DT_PEW" copy "${IARGS[@]}" "$LOCAL_TMP/into.txt" /tmp/copytest/intodir >/dev/null
dir_mode="$(dt::exec "$UBUNTU" stat -c '%a' /tmp/copytest/intodir 2>&1 | grep -v 'Output logged')"
file_mode="$(dt::exec "$UBUNTU" stat -c '%a' /tmp/copytest/intodir/into.txt 2>&1 | grep -v 'Output logged')"
if [ "$dir_mode" = "750" ] && [ "$file_mode" = "640" ]; then
    dt::pass "single file into an existing dir (no '/'): file gets the mode, dir untouched"
else
    dt::fail "single file into existing dir: expected dir 750 / file 640, got dir $dir_mode / file $file_mode"
fi

# --- several sources, DEST without a trailing '/': still a directory ---
dt::exec "$UBUNTU" bash -c 'mkdir -p /tmp/copytest/multi && chown testuser:testuser /tmp/copytest/multi' >/dev/null
"$DT_PEW" copy "${IARGS[@]}" "$LOCAL_TMP/a.txt" "$LOCAL_TMP/b.txt" /tmp/copytest/multi >/dev/null
a="$(dt::exec "$UBUNTU" cat /tmp/copytest/multi/a.txt 2>&1 | grep -v 'Output logged')"
b="$(dt::exec "$UBUNTU" cat /tmp/copytest/multi/b.txt 2>&1 | grep -v 'Output logged')"
if [ "$a" = "file-a" ] && [ "$b" = "file-b" ]; then
    dt::pass "multiple sources, dest without '/': land inside the directory"
else
    dt::fail "multi-source, no '/': got a='$a' b='$b'"
fi

plan="$("$DT_PEW" copy "${IARGS[@]}" --dry-run "$LOCAL_TMP/a.txt" "$LOCAL_TMP/b.txt" /tmp/copytest/multi 2>&1)"
if [[ "$plan" == *"/tmp/copytest/multi/a.txt"* ]] && [[ "$plan" != *"/tmp/copytest/multia.txt"* ]] \
        && [[ "$plan" == *'[ -d "$t" ]'* ]]; then
    dt::pass "--dry-run shows the joined paths and the directory check"
else
    dt::fail "--dry-run plan: $plan"
fi

# --- --same: absolute-path source, no DEST ---
mkdir -p "$LOCAL_TMP/tmp/copytest"
echo "same-path-content" > "$LOCAL_TMP/tmp/copytest/same.txt"
# --same pushes to the identical ABSOLUTE path on the remote host, so the
# source itself must live at that absolute path locally too.
mkdir -p /tmp/copytest
cp "$LOCAL_TMP/tmp/copytest/same.txt" /tmp/copytest/same.txt
"$DT_PEW" copy "${IARGS[@]}" --same /tmp/copytest/same.txt >/dev/null
remote_same="$(dt::exec "$UBUNTU" cat /tmp/copytest/same.txt 2>&1 | grep -v 'Output logged')"
if [ "$remote_same" = "same-path-content" ]; then
    dt::pass "--same pushes to the identical absolute remote path"
else
    dt::fail "--same: expected 'same-path-content', got: $remote_same"
fi
rm -f /tmp/copytest/same.txt

# --- --same where the identical path is a directory on the host: rsync
# puts the file inside it, pew warns saying where, and chmod/chown hit the
# file, never the directory ---
echo "same-into-dir" > /tmp/copytest/samedir.conf
chmod 640 /tmp/copytest/samedir.conf
dt::exec "$UBUNTU" bash -c 'mkdir -p /tmp/copytest/samedir.conf && chown testuser:testuser /tmp/copytest/samedir.conf && chmod 750 /tmp/copytest/samedir.conf' >/dev/null
same_err="$("$DT_PEW" copy "${IARGS[@]}" --same /tmp/copytest/samedir.conf 2>&1 >/dev/null)"
dir_mode="$(dt::exec "$UBUNTU" stat -c '%a' /tmp/copytest/samedir.conf 2>&1 | grep -v 'Output logged')"
file_mode="$(dt::exec "$UBUNTU" stat -c '%a' /tmp/copytest/samedir.conf/samedir.conf 2>&1 | grep -v 'Output logged')"
if [[ "$same_err" == *"/tmp/copytest/samedir.conf is a directory there, so --same put the file inside it: /tmp/copytest/samedir.conf/samedir.conf"* ]]; then
    dt::pass "--same into a remote directory warns where the file went"
else
    dt::fail "--same into a directory: expected the warning, got: $same_err"
fi
if [ "$dir_mode" = "750" ] && [ "$file_mode" = "640" ]; then
    dt::pass "--same into a remote directory: file gets the mode, dir untouched"
else
    dt::fail "--same into a directory: expected dir 750 / file 640, got dir $dir_mode / file $file_mode"
fi
rm -f /tmp/copytest/samedir.conf

# --- --owner/--group/--mode overrides (needs --root to actually chown) ---
echo "owned-content" > "$LOCAL_TMP/owned.txt"
"$DT_PEW" copy "${IARGS_ROOT[@]}" --owner testuser --group testuser --mode 600 "$LOCAL_TMP/owned.txt" /tmp/copytest/owned.txt >/dev/null
stat_out="$(dt::exec "$UBUNTU" stat -c '%U:%G:%a' /tmp/copytest/owned.txt 2>&1 | grep -v 'Output logged')"
if [ "$stat_out" = "testuser:testuser:600" ]; then
    dt::pass "--owner/--group/--mode overrides applied correctly"
else
    dt::fail "--owner/--group/--mode: expected 'testuser:testuser:600', got: $stat_out"
fi

# --- fs.protected_regular regression: rsync-based copy succeeds where a
# plain scp overwrite of a pre-existing, differently-owned file in a
# sticky world-writable dir is blocked by kernel hardening ---
dt::exec "$UBUNTU" bash -c '
    mkdir -p /tmp/lockedbox
    chown testuser:testuser /tmp/lockedbox
    chmod 1777 /tmp/lockedbox
    echo original > /tmp/lockedbox/target.txt
    chown root:root /tmp/lockedbox/target.txt
    chmod 666 /tmp/lockedbox/target.txt
' >/dev/null

echo "updated-via-scp" > "$LOCAL_TMP/scp-src.txt"
if scp -F ~/.config/dockerland/ssh_config "$LOCAL_TMP/scp-src.txt" "pew-ubuntu-latest-ssh-alpha:/tmp/lockedbox/target.txt" >/dev/null 2>&1; then
    dt::fail "regression baseline: expected raw scp overwrite to be blocked by fs.protected_regular, but it succeeded"
else
    dt::pass "regression baseline: raw scp overwrite of locked file is blocked (reproduces the original bug condition)"
fi
after_scp="$(dt::exec "$UBUNTU" cat /tmp/lockedbox/target.txt 2>&1 | grep -v 'Output logged')"
if [ "$after_scp" != "original" ]; then
    dt::fail "regression baseline: file content changed despite blocked scp: $after_scp"
fi

mkdir -p "$LOCAL_TMP/tmp/lockedbox"
echo "updated-via-pew" > "$LOCAL_TMP/tmp/lockedbox/target.txt"
cp "$LOCAL_TMP/tmp/lockedbox/target.txt" /tmp/lockedbox_src_for_same.txt 2>/dev/null || true
"$DT_PEW" copy "${IARGS[@]}" "$LOCAL_TMP/tmp/lockedbox/target.txt" /tmp/lockedbox/target.txt >/dev/null 2>&1
after_pew="$(dt::exec "$UBUNTU" cat /tmp/lockedbox/target.txt 2>&1 | grep -v 'Output logged')"
if [ "$after_pew" = "updated-via-pew" ]; then
    dt::pass "pew copy (rsync-based) succeeds where raw scp was blocked - the fs.protected_regular fix"
else
    dt::fail "pew copy over locked file: expected 'updated-via-pew', got: $after_pew"
fi
rm -f /tmp/lockedbox_src_for_same.txt

dt::summary
