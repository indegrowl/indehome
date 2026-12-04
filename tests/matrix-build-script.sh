#!/usr/bin/env bash
# Tests for scripts/matrix-build.sh with stubbed podman, ssh and sleep (each logs its argv).
# openssl and ssh-keygen are the real ones. Run: bash tests/matrix-build-script.sh scripts/matrix-build.sh
set -uo pipefail
SCRIPT=$(realpath "${1:?usage: matrix-build-script.sh <path to scripts/matrix-build.sh>}")
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

# Stubs. podman: `container exists` says yes while $W/running exists; `run -d` creates it; a
# run building the VM prints a fake VM path. ssh: `systemctl poweroff` removes $W/running.
mkdir "$W/bin"
stub() { printf '#!/usr/bin/env bash\necho "%s $*" >> "$LOG"\n%s\n' "$1" "${2:-}" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
stub podman 'case " $* " in
  *" container exists "*) [ -e "$RUNNING" ]; exit ;;
  *"config.system.build.vm"*) echo /nix/store/fake-matrix-build-vm ;;
  *" run -d "*) : > "$RUNNING" ;;
esac; exit 0'
# (HANG=1: the VM ignores the poweroff.)
stub ssh 'case " $* " in *" systemctl poweroff"*) [ "${HANG:-0}" = 1 ] || rm -f "$RUNNING" ;; esac; exit 0'
stub sleep
export PATH="$W/bin:$PATH" RUNNING=$W/running

# A fresh desktop: empty source folders, no work folder yet.
setup() {
  T=$W/$1; mkdir -p "$T/telegram" "$T/whatsapp"
  export LOG=$T/log MATRIX_BUILD_WORK=$T/work MATRIX_BUILD_TELEGRAM=$T/telegram MATRIX_BUILD_WHATSAPP=$T/whatsapp
  unset MATRIX_SERVER_NAME MATRIX_BUILD_ALLOW_EMPTY
  rm -f "$RUNNING"; : > "$LOG"
}
files="as_token hs_token registration.yaml synapse-runtime.yaml ssh_key ssh_key.pub"
modes() { for f in $files; do stat -c "%n %a" "$T/work/$f"; done; }
sums() { (cd "$T/work" && sha256sum $files); }

setup noname
out=$(bash "$SCRIPT" prepare 2>&1); rc=$?
check prepare_needs_server_name '[ $rc -ne 0 ] && grep -q MATRIX_SERVER_NAME <<<"$out" && [ ! -e "$T/work" ]'
out=$(MATRIX_SERVER_NAME='bad name: x' bash "$SCRIPT" prepare 2>&1); rc=$?
check prepare_rejects_bad_server_name '[ $rc -ne 0 ] && [ ! -e "$T/work" ]'

setup prepare
out=$(MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare 2>&1); rc=$?
as=$(cat "$T/work/as_token" 2>/dev/null); hs=$(cat "$T/work/hs_token" 2>/dev/null)
check prepare_writes_work_folder '[ $rc -eq 0 ] && [ "$(stat -c %a "$T/work")" = 700 ] \
  && grep -qxE "[0-9a-f]{64}" <<<"$as" && grep -qxE "[0-9a-f]{64}" <<<"$hs" && [ "$as" != "$hs" ]'
check generated_files_are_0600 '[ "$(modes | grep -cE " 600$")" = 6 ]'
reg=$T/work/registration.yaml
check registration_is_the_appservice 'grep -qx "id: matrix-import" $reg && grep -qx "url: null" $reg \
  && grep -qx "as_token: \"$as\"" $reg && grep -qx "hs_token: \"$hs\"" $reg \
  && grep -qx "sender_localpart: matrix-import" $reg && grep -qx "rate_limited: false" $reg \
  && grep -qxF "    - exclusive: false" $reg && grep -qxF "      regex: \"^@(indegrowl|lunastixx):.*\$\"" $reg \
  && ! grep -qE "aliases|rooms" $reg'
rt=$T/work/synapse-runtime.yaml
check runtime_has_server_name 'grep -qx "server_name: \"matrix.home.test\"" $rt \
  && grep -qx "public_baseurl: \"https://matrix.home.test/\"" $rt'
check ssh_key_pair 'head -n1 "$T/work/ssh_key" | grep -q "BEGIN OPENSSH PRIVATE KEY" && grep -q "^ssh-ed25519 " "$T/work/ssh_key.pub"'
check prepare_never_starts_podman '! grep -q "^podman" $LOG'

before=$(sums)
out=$(MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare 2>&1); rc=$?
check prepare_twice_keeps_tokens_and_key '[ $rc -eq 0 ] && [ "$(sums)" = "$before" ]'
echo started > "$T/work/state.sqlite"
out=$(MATRIX_SERVER_NAME=other.home.test bash "$SCRIPT" prepare 2>&1); rc=$?
check prepare_refuses_existing_state '[ $rc -ne 0 ] && grep -q state.sqlite <<<"$out" && [ "$(sums)" = "$before" ] \
  && [ "$(cat "$T/work/state.sqlite")" = started ]'

# prepare never renames the server under existing tokens and files; a lost public key comes back.
setup rename
MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare >/dev/null 2>&1
before=$(cat "$T/work/synapse-runtime.yaml")
out=$(MATRIX_SERVER_NAME=other.home.test bash "$SCRIPT" prepare 2>&1); rc=$?
check prepare_refuses_other_server_name '[ $rc -ne 0 ] && grep -q "matrix.home.test" <<<"$out" \
  && [ "$(cat "$T/work/synapse-runtime.yaml")" = "$before" ]'
pub=$(cat "$T/work/ssh_key.pub"); rm "$T/work/ssh_key.pub"; key=$(sha256sum < "$T/work/ssh_key")
out=$(MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare 2>&1); rc=$?
check prepare_restores_public_key '[ $rc -eq 0 ] && [ "$(sha256sum < "$T/work/ssh_key")" = "$key" ] \
  && [ "$(cut -d" " -f1-2 "$T/work/ssh_key.pub")" = "$(cut -d" " -f1-2 <<<"$pub")" ] \
  && [ "$(stat -c %a "$T/work/ssh_key.pub")" = 600 ]'

# An import's progress (state.sqlite) without its disk image: the database it points into is gone,
# and a new image would restore the snapshot under it. start refuses before building anything.
setup lostdisk
MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare >/dev/null 2>&1
echo key > "$T/work/signing.key"; echo dump > "$T/work/snapshot.dump"; echo started > "$T/work/state.sqlite"; : > "$LOG"
sha256sum < "$T/work/snapshot.dump" | cut -d" " -f1 > "$T/work/snapshot.id"
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_refuses_state_without_disk '[ $rc -ne 0 ] && grep -q "fresh work folder" <<<"$out" && ! grep -q "^podman run" $LOG'
out=$(MATRIX_BUILD_ALLOW_EMPTY=1 bash "$SCRIPT" start 2>&1); rc=$?
check allow_empty_refuses_state_without_disk '[ $rc -ne 0 ] && ! grep -q "^podman run" $LOG'
: > "$T/work/matrix-build.qcow2"
# The disk is there, but the VM never shut down cleanly (no clean-shutdown marker, which the VM
# writes once Postgres has stopped): Postgres runs without flushing, so the disk lost writes that
# state.sqlite still records. Resuming would skip them forever.
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_refuses_after_unclean_stop '[ $rc -ne 0 ] && grep -qF "unclean stop: start a fresh work folder" <<<"$out" \
  && ! grep -q "^podman run" $LOG'
: > "$T/work/clean-shutdown"
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_resumes_with_disk '[ $rc -eq 0 ] && grep -q "^podman run -d " $LOG'
bash "$SCRIPT" stop >/dev/null 2>&1
# A VM that ignores the poweroff is killed: that is an unclean stop, and stop says so.
: > "$RUNNING"; : > "$LOG"
out=$(HANG=1 bash "$SCRIPT" stop 2>&1); rc=$?
check stop_kill_warns_unclean 'grep -q "^podman stop" $LOG && grep -qF "unclean stop" <<<"$out" \
  && grep -qF "start a fresh work folder" <<<"$out"'
rm -f "$RUNNING"

# start: needs prepare, the signing key and a snapshot (or MATRIX_BUILD_ALLOW_EMPTY=1).
setup start
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_needs_prepare '[ $rc -ne 0 ] && ! grep -q "^podman run" $LOG'
MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare >/dev/null 2>&1
echo key > "$T/work/signing.key"
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_needs_snapshot '[ $rc -ne 0 ] && grep -q snapshot.dump <<<"$out" && ! grep -q "^podman run" $LOG'
out=$(MATRIX_BUILD_ALLOW_EMPTY=1 bash "$SCRIPT" start 2>&1); rc=$?
check allow_empty_starts_without_snapshot '[ $rc -eq 0 ] && [ -e "$T/work/allow-empty" ] && [ -e "$RUNNING" ]'
bash "$SCRIPT" stop >/dev/null 2>&1

setup run
MATRIX_SERVER_NAME=matrix.home.test bash "$SCRIPT" prepare >/dev/null 2>&1
echo key > "$T/work/signing.key"; echo dump > "$T/work/snapshot.dump"; : > "$T/work/allow-empty"; : > "$LOG"
# The snapshot's ID (matrix-move snapshot writes it next to the dump) comes along: the VM restores
# only a dump that matches it, and its dump leaves it next to build.dump for matrix-move apply.
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_needs_snapshot_id '[ $rc -ne 0 ] && grep -q snapshot.id <<<"$out" && ! grep -q "^podman run" $LOG'
echo 0000 > "$T/work/snapshot.id"
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_refuses_snapshot_id_of_another_dump '[ $rc -ne 0 ] && grep -q snapshot.id <<<"$out" && ! grep -q "^podman run" $LOG'
sha256sum < "$T/work/snapshot.dump" | cut -d" " -f1 > "$T/work/snapshot.id"
out=$(bash "$SCRIPT" start 2>&1); rc=$?
build=$(grep "^podman run .*system\.build\.vm" $LOG); vm=$(grep "^podman run -d " $LOG)
check start_builds_then_runs '[ $rc -eq 0 ] && [ "$(grep -c "^podman run" $LOG)" = 2 ] \
  && grep -qF ".#nixosConfigurations.matrix-build.config.system.build.vm" <<<"$build" \
  && [ "$(grep -n "^podman run" $LOG | head -n1 | cut -d: -f2-)" = "$build" ] && [ ! -e "$T/work/allow-empty" ]'
check vm_run_has_the_three_mounts 'grep -qF " -v $T/work:/work " <<<"$vm" \
  && grep -qF " -v $T/telegram:/src/telegram:ro " <<<"$vm" && grep -qF " -v $T/whatsapp:/src/whatsapp:ro " <<<"$vm" \
  && [ "$(grep -o " -v [^ ]*" <<<"$vm" | grep -c ":/src/")" = 2 ]'
check vm_runs_the_built_vm 'grep -qF "/nix/store/fake-matrix-build-vm" <<<"$vm" && grep -qF "NIX_DISK_IMAGE=/work/" <<<"$vm" \
  && grep -qF "/work/vm.log" <<<"$vm"'
check build_sees_no_private_folder '! grep -qE "$T/(work|telegram|whatsapp)" <<<"$build"'
check start_waits_for_vm 'grep -qE "^ssh .*-p 2222 .*root@127\.0\.0\.1 true$" $LOG && grep -qE "^ssh .* matrix-build-wait$" $LOG \
  && grep -qF -- "-i $T/work/ssh_key " $LOG'
: > "$LOG"
out=$(bash "$SCRIPT" start 2>&1); rc=$?
check start_refuses_while_running '[ $rc -ne 0 ] && ! grep -q "^podman run" $LOG'

: > "$LOG"
bash "$SCRIPT" ssh matrix-import measure >/dev/null 2>&1; rc=$?
check ssh_runs_in_vm '[ $rc -eq 0 ] && grep -qE "^ssh .*root@127\.0\.0\.1 matrix-import measure$" $LOG'
: > "$LOG"
bash "$SCRIPT" dump >/dev/null 2>&1; rc=$?
check dump_runs_in_vm '[ $rc -eq 0 ] && grep -qE "^ssh .*root@127\.0\.0\.1 matrix-build-dump$" $LOG'
: > "$LOG"
bash "$SCRIPT" stop >/dev/null 2>&1; rc=$?
check stop_powers_off '[ $rc -eq 0 ] && grep -qE "^ssh .* systemctl poweroff$" $LOG && [ ! -e "$RUNNING" ] \
  && ! grep -q "^podman stop" $LOG'
out=$(bash "$SCRIPT" dump 2>&1); rc=$?
check dump_needs_running_vm '[ $rc -ne 0 ]'

setup usage
bash "$SCRIPT" >/dev/null 2>&1; rc1=$?
bash "$SCRIPT" bogus >/dev/null 2>&1; rc2=$?
check bad_usage_fails '[ $rc1 -ne 0 ] && [ $rc2 -ne 0 ] && [ ! -s $LOG ]'

echo "$fails failed"; [ $fails -eq 0 ]
