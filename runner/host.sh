#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT

# Source the helpers with a dummy argument (--). Otherwise Bash 5.2
# can spend quadratic time processing a long list of test arguments.

# Disable job control so $! identifies the detached emulator. Expand
# /proc/self/fd/* so it cannot inherit the lock or caller descriptors.
set +fm
unset GLOBIGNORE
shopt -u failglob

# Keep shell traces out of the descriptors reserved for VM communication.
if [[ "${BASH_XTRACEFD:-}" =~ ^[[:space:]]*[+]?0*([4-9])$ ]]; then
  exec {trace_fd}>&"${BASH_REMATCH[1]}"
  BASH_XTRACEFD="${trace_fd}"
fi

# An inherited read timeout can wake a watcher and tear down a live VM.
# Only use the explicit deadlines set by the runner.
unset TMOUT

# A foreground command can swallow SIGINT sent to the runner alone.
# Propagate it before submitting a test, even if packaging succeeds.
trap -- 'trap - INT; kill -INT -- "$$"' INT

# Stop short-lived children even if the runner is killed before its
# EXIT trap runs. Detached VMs and servers outlive the runner.
pdeathsig=()
if setpriv --pdeathsig KILL -- true 2>/dev/null; then
  pdeathsig=(setpriv --pdeathsig KILL --)
fi
# A runner can die between fork and setpriv. Check the parent after
# installing the signal and before starting any long-running command.
# shellcheck disable=SC2016 # Expanded by the child shell.
check_parent=(/bin/sh -c '[ "$PPID" = "$0" ] && exec "$@"')
runner_child=("${pdeathsig[@]}" "${check_parent[@]}" "$$")

# Waiting for flock in the foreground can swallow an interrupt sent
# to the runner alone. Let the caller's EXIT trap stop the waiter.
vm_pid=''
lock_vm() {
  "${runner_child[@]}" flock -w 600 9 5<&- </dev/null >/dev/null 2>&1 &
  vm_pid=$!
  wait "${vm_pid}" || return 1
  vm_pid=''
}

# Detached processes must not keep the lock or the caller's pipes open.
close_fds() {
  local fd
  set +x
  for fd in /proc/self/fd/*; do
    fd=${fd##*/}
    if ((fd > 2)); then
      exec {fd}>&-
    fi
  done
}

# Keep a cleanup reader outside the runner's process group for SIGKILL.
# An empty line acknowledges cleanup. A shared VM can also register
# its status waiter before the runner closes the pipe.
cleanup_pid=''
watch_cleanup() {
  local reader waiter='' line
  mkfifo -- "$1/cleanup"
  exec 4<>"$1/cleanup"
  # Open the read end before the runner can remove the staging directory.
  exec {reader}<"$1/cleanup"
  set -m
  {
    set +m
    close_fds
    while IFS= read -r line; do
      [[ -n "${line}" ]] || exit 0
      waiter="${line}"
    done
    "$2" "${waiter}"
  } >/dev/null 2>&1 <&"${reader}" &
  cleanup_pid=$!
  set +m
  exec {reader}<&-
}
finish_cleanup() {
  if [[ -n "${cleanup_pid}" ]]; then
    printf '\n' >&4
    # A suspended reader must not block exit or keep the VM lock held.
    kill -CONT -- "${cleanup_pid}" 2>/dev/null || true
    wait "${cleanup_pid}" || true
    cleanup_pid=''
  fi
}
