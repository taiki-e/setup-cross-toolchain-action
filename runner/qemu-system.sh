#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT

bail() {
  printf >&2 'error: %s\n' "$*"
  exit 1
}

tmp=$(mktemp -d -- "${image_dir:?}/run.XXXXXXXXXX")
vm_pid=''
output_pid=''
# shellcheck disable=SC2329 # false positive
cleanup() {
  if [[ -n "${vm_pid}" ]]; then
    kill -- "${vm_pid}" 2>/dev/null || true
    wait "${vm_pid}" 2>/dev/null || true
    if [[ -f "${tmp}/boot.log" ]]; then
      cat -- "${tmp}/boot.log" >&2 || true
    fi
  fi
  if [[ -n "${output_pid}" ]]; then
    kill -- "${output_pid}" 2>/dev/null || true
    wait "${output_pid}" 2>/dev/null || true
  fi
  rm -rf -- "${tmp:?}"
}
trap -- cleanup EXIT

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
  fallocate -d ram 2>/dev/null || true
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
  LC_ALL=C timeout --foreground -k 10s 11m "${tail}" -c "+$1" -f -s 0.01 --pid="${vm_pid}" console.log &
  output_pid=$!
}
wait_vm() {
  local ret=0
  wait "${vm_pid}" || ret=$?
  vm_pid=''
  wait "${output_pid}"
  output_pid=''
  return "${ret}"
}

# Stop the disposable VM once the guest has written its result. This
# avoids waiting for shutdown and a virtio disk flush panic on NetBSD.
wait_vm_status() {
  local line status
  while kill -0 -- "${vm_pid}" 2>/dev/null; do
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
