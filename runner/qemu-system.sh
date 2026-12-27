#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT

bail() {
  printf >&2 'error: %s\n' "$*"
  exit 1
}

# shellcheck source=runner/host.sh
. "${image_dir:?}/host.sh"

# timeout can be stopped or killed before forwarding a signal. Tie the
# lifetimes of both timeout and its child to their respective parents.
run_timeout() {
  local duration="$1"
  shift
  exec "${runner_child[@]}" timeout --foreground -k 10s "${duration}" \
    "${pdeathsig[@]}" "${check_parent[@]}" "${BASHPID}" "$@"
}

tmp=''
qemu=()
cold_boot=''
output_pid=''
stop_child() {
  local sig=TERM
  if [[ ${#pdeathsig[@]} -gt 0 ]]; then
    sig=KILL
  fi
  # During a group signal, Bash can hang in wait if the child
  # already exited. Only wait when we sent the signal.
  if kill -"${sig}" -- "$1" 2>/dev/null; then
    # Without setpriv, let timeout forward TERM even if suspended.
    if [[ "${sig}" == TERM ]]; then
      kill -CONT -- "$1" 2>/dev/null || true
    fi
    wait "$1" 2>/dev/null || true
  fi
}
# shellcheck disable=SC2329 # false positive
cleanup() {
  if [[ -n "${vm_pid}" ]]; then
    stop_child "${vm_pid}"
    if [[ -n "${tmp}" && -f "${tmp}/boot.log" ]]; then
      cat -- "${tmp}/boot.log" >&2 || true
    fi
  fi
  if [[ -n "${output_pid}" ]]; then
    stop_child "${output_pid}"
  fi
  if [[ -n "${tmp}" ]]; then
    rm -rf -- "${tmp:?}"
  fi
  finish_cleanup
}
trap -- cleanup EXIT

# Wait before creating any files. A killed waiter cannot clean up
# its copy or hard link because the guest watcher has not started.
init_run() {
  if [[ -n "$1" ]]; then
    vm_name="$1"
    exec 9>>"${image_dir}/lock"
    lock_vm || bail "could not lock ${vm_name} VM"
  fi
  tmp=$(mktemp -d -- "${image_dir}/run.XXXXXXXXXX")
  CDPATH='' cd -P -- "${tmp}" || exit 1
  if [[ -z "$1" ]]; then
    watch_cleanup "${tmp}" cleanup
  fi
}

# Use the executable opened before waiting for the VM. Prefer a hard
# link when the binary is still linked on the same filesystem.
stage_test() {
  if [[ "$(stat -Lc %a -- /proc/self/fd/5)" != 755 ]] || ! ln -L -- /proc/self/fd/5 "$1" 2>/dev/null; then
    "${runner_child[@]}" install -m 0755 -- /proc/self/fd/5 "$1"
  fi
  exec 5<&-
}

# Save the guest once it is waiting for the per-test payload.
save_vm() {
  local line
  printf '%s\n' \
    '{"execute":"qmp_capabilities"}' \
    '{"execute":"migrate-set-capabilities","arguments":{"capabilities":[{"capability":"events","state":true}]}}' \
    '{"execute":"migrate","arguments":{"uri":"file:state"}}' >&"${VM[1]}"
  while true; do
    LC_ALL=C IFS= read -r line || bail "$1 VM exited before saving state"
    case "${line}" in
      *'"error":'*) bail "could not save $1 VM: ${line}" ;;
      *'"event": "MIGRATION"'*)
        case "${line}" in
          *'"status": "completed"'*) break ;;
          *'"status": "failed"'* | *'"status": "cancelled"'*) bail "could not save $1 VM: ${line}" ;;
        esac
        ;;
    esac
  done <&"${VM[0]}"
  printf '%s\n' '{"execute":"quit"}' >&"${VM[1]}"
  wait "${vm_pid}"
  vm_pid=''
  [[ -s ram && -s state ]] || bail "QEMU did not save the $1 VM"
  # Reclaim zero pages touched during boot if the filesystem supports it.
  "${runner_child[@]}" fallocate -d ram 2>/dev/null || true
  # Only publish the ready marker after the RAM file is in place.
  mv -T -- ram ../ram
  mv -T -- state ../state
}

# QEMU writes serial data without blocking. If the caller's pipe fills
# up, the guest can report success before the last console bytes arrive.
# Stream a regular file instead and drain it even if QEMU fails.
start_vm() {
  : >console.log
  # The guest consumes its own payload. Keep QEMU off the caller's stdin.
  "$@" </dev/null >|console.log &
  vm_pid=$!
  stream_console 1
}
stream_console() {
  # Ubuntu 26.04's default tail can exit on --pid before draining the file.
  local tail=tail
  if type -P gnutail >/dev/null; then
    tail=gnutail
  fi
  # A blocked write can keep tail alive even after QEMU times out.
  # Allow one minute beyond the longest VM timeout to drain the file.
  LC_ALL=C run_timeout 11m "${tail}" -c "+$1" -f -s 0.01 --pid="${vm_pid}" console.log &
  output_pid=$!
}
wait_vm() {
  local ret=0
  # tail --pid drains the console after the VM exits. If the reader
  # closes its pipe early, let cleanup stop the VM immediately.
  wait "${output_pid}"
  output_pid=''
  wait "${vm_pid}" || ret=$?
  vm_pid=''
  return "${ret}"
}

# Stop the disposable VM once the guest has written its result. This
# avoids waiting for shutdown and a virtio disk flush panic on NetBSD.
wait_vm_status() {
  local line status
  while kill -0 -- "${vm_pid}" 2>/dev/null && kill -0 -- "${output_pid}" 2>/dev/null; do
    if LC_ALL=C IFS= read -r line <status && [[ "${line}" != run ]]; then
      printf '%s\n' '{"execute":"qmp_capabilities"}' '{"execute":"quit"}' 1<>qmp.in
      break
    fi
    # Wait without spawning sleep on every poll. Open both FIFOs read/write
    # so that a concurrent QEMU exit cannot block the runner in open().
    LC_ALL=C IFS= read -r -t 0.02 _ || true
  done <>qmp.out
  wait_vm

  # Only accept one decimal exit code followed by zero padding from dd.
  status=$(head -c 512 status | tr '\0 ' ' x')
  if [[ ${#status} -ne 512 || ! "${status}" =~ ^(0|[1-9][0-9]{0,2})$'\n'\ +$ ]] || ((BASH_REMATCH[1] > 255)); then
    bail "$1 guest did not report a valid exit status"
  fi
  exit "${BASH_REMATCH[1]}"
}

# QEMU keeps both ends of the QMP pipes open. Wait for the reply to
# this command, ignoring asynchronous events.
monitor() {
  local line
  printf '{"execute":"%s","id":"%s"}\n' "$1" "$1" 1<>qmp.in
  while LC_ALL=C IFS= read -r -t 5 line; do
    case "${line}" in
      *'"error":'*) return 1 ;;
      *'"return":'*)
        [[ "${line}" == *"\"id\": \"$1\""* ]] || return 1
        [[ "$1" != query-status || "${line}" == *'"status": "paused"'* ]] || return 1
        return 0
        ;;
    esac
  done <>qmp.out
  return 1
}

guest_alive() {
  [[ "${guest_pid:-}" =~ ^[1-9][0-9]*$ && /proc/${guest_pid}/exe -ef "${qemu[0]}" ]] || return 1
  # A moved or deleted directory still has the same device and inode
  # while QEMU holds it open. Only use this identity to stop the VM.
  if [[ ! /proc/${guest_pid}/cwd -ef . ]]; then
    [[ "${1:-}" == stop && -s "${image_dir}/guest.dir" ]] || return 1
    local dir
    dir=$(stat -Lc '%d:%i' -- "/proc/${guest_pid}/cwd" 2>/dev/null) || return 1
    [[ "${dir}" == "$(<"${image_dir}/guest.dir")" ]] || return 1
  fi
}

stop_guest() {
  if [[ -p qmp.in ]]; then
    printf '%s\n' '{"execute":"quit"}' 1<>qmp.in || true
  fi
  # A stopped emulator cannot process quit and can block cleanup's wait.
  # Only signal our startup child or the QEMU process in this directory.
  if [[ -n "${vm_pid}" && "${vm_pid}" == "${guest_pid:-}" && /proc/${vm_pid}/cwd -ef . ]]; then
    kill -KILL -- "${vm_pid}" 2>/dev/null || true
  elif guest_alive stop; then
    sleep 0.1
    if guest_alive stop; then
      kill -KILL -- "${guest_pid}" 2>/dev/null || true
    fi
  fi
}

discard_guest() {
  stop_guest
  if [[ -s boot.log ]]; then
    cat -- boot.log >&2 || true
  fi
  if [[ -s qemu.log ]]; then
    cat -- qemu.log >&2 || true
  fi
  rm -rf -- "${image_dir:?}/guest" "${image_dir}/guest.pid" "${image_dir}/guest.dir"
}

# Stream until the guest has unmounted the test image and QEMU has
# stopped. The next request can then safely overwrite the same disk.
wait_for_result() {
  local line
  printf '%s\n' "${BASHPID}" >&4
  close_fds
  SECONDS=0
  while ((SECONDS < 600)); do
    [[ /proc/$$/cwd -ef . ]] || return 1
    [[ "${image_dir}/guest" -ef . ]] || bail "${vm_name} VM lost its working directory"
    if [[ ! -s status || ! status -ef /proc/$$/fd/7 || ! console.log -ef /proc/$$/fd/8 ]]; then
      bail "${vm_name} VM lost its status or console file"
    fi
    if LC_ALL=C IFS= read -r line <status && [[ "${line}" != "${request}" ]]; then
      monitor stop || bail "could not pause ${vm_name} VM"
      return
    fi
    guest_alive || bail "${vm_name} VM exited during test"
    LC_ALL=C IFS= read -r -t 0.02 _ || true
  done <>qmp.out
  bail "${vm_name} VM timed out"
}

# The status waiter finishes before the console reader drains the log.
# Keep watching for cancellation until both have finished.
cleanup_guest() {
  # A suspended waiter cannot check its parent and keeps stderr open.
  # A later invocation may already own a different guest directory.
  if [[ "$1" =~ ^[1-9][0-9]*$ && /proc/$1/exe -ef /proc/self/exe && /proc/$1/cwd -ef . ]]; then
    kill -KILL -- "$1" 2>/dev/null || true
  fi
  # A delayed reader may still be running after another invocation
  # claimed the idle guest. Only stop a guest this request acquired.
  if [[ -z "${paused}" || -f "${request}" ]]; then
    stop_guest
  fi
  rm -rf -- "${tmp:?}"
}

# QEMU keeps these files open. Recreating a missing disk by name would
# leave the host and guest waiting on different files. Only the final
# field (the length of the console log) may change during a test.
guest_files() {
  stat -c '%d:%i:%s' -- status payload.img qmp.in qmp.out console.log
}

# Keep the emulator paused while idle, including between workflow steps.
# Only a successful, clean invocation publishes the idle marker.
start_guest() {
  paused=''
  request="${tmp##*/}"
  mkdir -p -- "${image_dir}/guest"
  CDPATH='' cd -P -- "${image_dir}/guest" || exit 1
  trap -- 'discard_guest; cleanup' EXIT
  guest_pid=''
  if [[ -s ../guest.pid ]]; then
    guest_pid=$(<../guest.pid)
    if [[ -s idle && -p qmp.in && -p qmp.out ]] && guest_alive \
      && vm_files=$(guest_files 2>/dev/null) && [[ "$(<idle)" == "${guest_pid}"$'\n'"${vm_files}" ]] && monitor query-status; then
      paused=1
      watch_cleanup "${tmp}" cleanup_guest
      # Claim the guest atomically, even if the runner dies during mv.
      mv -- idle "${request}"
      return
    fi
  fi
  # A damaged PID file must not strand a stopped guest that cannot
  # process a QMP quit command. Only use the idle record for cleanup.
  if [[ -s idle ]] && ! guest_alive stop; then
    IFS= read -r guest_pid <idle || guest_pid=''
  fi
  discard_guest
  mkdir -- "${image_dir}/guest"
  CDPATH='' cd -P -- "${image_dir}/guest" || exit 1
  truncate -s "$1" status
  truncate -s 5G payload.img
  mkfifo qmp.in qmp.out
  stat -c '%d:%i' . >../guest.dir
  if [[ -p "${tmp}/console.in" ]]; then
    # PowerNV needs input on its serial console during boot.
    mv -- "${tmp}/console.in" .
  elif [[ -z "${cold_boot}" ]]; then
    serial=(-serial file:console.log -incoming file:../state)
  fi
  # Detach from Cargo's terminal, pipes and lock. QEMU's -daemonize
  # can leave a restored guest stuck in the incoming migration state.
  coproc VM {
    # Start only after the cleanup reader can stop this detached VM.
    IFS= read -r _ || exit 1
    close_fds
    TMPDIR="${image_dir}/guest" exec setsid "${qemu[@]}" "${serial[@]}" -qmp pipe:qmp </dev/null >qemu.log 2>&1
  }
  guest_pid=$!
  vm_pid="${guest_pid}"
  watch_cleanup "${tmp}" cleanup_guest
  printf '%s\n' "${guest_pid}" >../guest.pid
  printf '\n' >&"${VM[1]}"
  local line
  LC_ALL=C IFS= read -r -t 15 line <>qmp.out || bail "no QMP greeting from ${vm_name} VM"
  monitor qmp_capabilities || bail "could not connect to ${vm_name} VM"
  if [[ -n "${cold_boot}" ]]; then
    wait_for_boot
    mv -- boot.log console.log
  fi
  vm_files=$(guest_files)
  vm_pid=''
}

run_guest() {
  local start end line result pattern files
  # The payload builder can take a while. Verify the files before
  # releasing the guest and pin both descriptors for the waiter.
  exec 7<status 8<console.log
  files=$(guest_files)
  if [[ "${files%:*}" != "${vm_files%:*}" || (-n "${paused}" && "${files}" != "${vm_files}") ]]; then
    bail "${vm_name} VM files changed during staging"
  fi
  # The guest now has its own image. Release the staging files.
  export TMPDIR="${image_dir}/guest"
  rm -rf -- "${tmp:?}"
  tmp=''
  start=${files##*:}
  printf '%s\n' "${request}" | "${runner_child[@]}" dd of=status bs=512 count=1 conv=sync,notrunc status=none
  if [[ -n "${paused}" ]]; then
    monitor cont || bail "could not resume ${vm_name} VM"
  fi
  wait_for_result </dev/null >/dev/null &
  vm_pid=$!
  # If the console reader fails, stop the status waiter before QEMU so it
  # does not report the cancellation as a guest failure.
  trap -- 'cleanup; discard_guest' EXIT
  stream_console "$((start + 1))" 4>&- 9>&-
  wait_vm
  files=$(guest_files)
  end=${files##*:}
  [[ "${files%:*}" == "${vm_files%:*}" && "${end}" -ge "${start}" ]] || bail "${vm_name} VM files changed during test"
  LC_ALL=C IFS= read -r line <status
  pattern="^(done|exit) ${request/./[.]} (0|[1-9][0-9]{0,2})$"
  if [[ ! "${line}" =~ ${pattern} ]] || ((BASH_REMATCH[2] > 255)) \
    || ! printf '%s\n' "${line}" | dd bs=512 count=1 conv=sync status=none | cmp -s -n 512 status -; then
    bail "${vm_name} guest did not report a valid exit status"
  fi
  result="${BASH_REMATCH[2]}"
  if [[ "${BASH_REMATCH[1]}" == 'done' && "${result}" == 0 ]]; then
    # Release drained output without changing QEMU's file offset.
    # Only do this when the log crosses a MiB boundary.
    if ((end / 1048576 > start / 1048576)); then
      "${runner_child[@]}" fallocate -p -l "${end}" console.log 2>/dev/null || true
    fi
    printf '%s\n' "${guest_pid}" "${files}" >|"${request}"
    finish_cleanup
    mv -T -- "${request}" idle
    trap -- cleanup EXIT
  fi
  exit "${result}"
}
