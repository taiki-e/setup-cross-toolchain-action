#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=runner/qemu-system.sh
. "${image_dir}/qemu-system.sh" --

# Keep RAM out of the migration stream. Each restore uses a private
# copy-on-write mapping of the same booted Linux guest.
run_qemu() {
  local ram_size=6G cpu=(-accel tcg -cpu max)
  if [[ -f ../kvm ]]; then
    cpu=(-accel kvm -cpu host)
  fi
  local ram="$1"
  shift
  # Use the existing virtio serial controller for bulk console output.
  # Keep the readiness and exit codes on a separate serial port.
  run_timeout 6m ../qemu/bin/qemu-system-x86_64 \
    -nodefaults \
    -display none \
    -monitor none \
    "${cpu[@]}" \
    -m "${ram_size}" \
    -object "memory-backend-file,id=ram,size=${ram_size},${ram}" \
    -machine memory-backend=ram \
    -global migration.x-ignore-shared=on \
    -device vmgenid,guid=auto \
    -device virtio-serial-pci \
    -device virtserialport,chardev=payload \
    -device virtconsole,chardev=console \
    -smp 2 \
    -no-reboot \
    -no-user-config \
    -nic none \
    "$@"
}

# A truncated RAM or migration file can still be nonempty. Check the
# files as a set, including the accelerator selected during boot.
snapshot_files() {
  local files=("${image_dir}/ram" "${image_dir}/state")
  if [[ -f "${image_dir}/kvm" ]]; then
    files+=("${image_dir}/kvm")
  fi
  LC_ALL=C TZ=UTC0 stat -c '%d:%i:%s:%z' -- "${files[@]}"
}
snapshot_ready() {
  local files
  [[ -s "${image_dir}/snapshot" ]] || return 1
  files=$(snapshot_files) || return 1
  [[ "$(<"${image_dir}/snapshot")" == "${files}" ]] || return 1
} 2>/dev/null

# Boot only when the runner is used. Concurrent doctests may race here.
prepare() {
  local line
  lock_vm || bail 'could not lock x32 VM'
  init_run ''
  snapshot_ready && return 0
  rm -f -- ../snapshot
  # QEMU must use the same accelerator and CPU on every restore.
  if [[ "$(uname -m)" == x86_64 && -r /dev/kvm && -w /dev/kvm ]]; then
    touch -- ../kvm
  else
    rm -f -- ../kvm
  fi

  # Keep the guest blocked in cpio until restored with a real payload.
  mkfifo payload.in payload.out
  : >ready
  coproc VM {
    # The saved RAM already contains the kernel and initramfs on restore.
    run_qemu mem-path=ram,share=on \
      -kernel ../linux \
      -initrd ../initrd.gz \
      -append 'console=hvc0 rdinit=/init syscall.x32=y random.trust_cpu=on panic=-1 quiet' \
      -chardev file,id=console,path=boot.log -serial null -serial file:ready \
      -chardev pipe,id=payload,path=payload -qmp stdio
  } 5<&-
  vm_pid=$!
  until LC_ALL=C IFS= read -r line <ready; do
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'x32 guest failed to boot'
    sleep 0.05
  done
  [[ "${line%$'\r'}" == ready ]] || bail 'x32 guest failed to boot'
  save_vm x32
  snapshot_files >snapshot
  mv -T -- snapshot ../snapshot
}

# Pin the executable without leaving copies or hard links behind
# if the runner is killed while waiting for the first boot.
exec 5<"$1"
shift
if snapshot_ready; then
  init_run ''
else
  prepare 9>>"${image_dir}/lock"
fi
stage_test test
if [[ $# -gt 0 ]]; then
  printf '%s\0' "$#" "$@"
fi >args

date -u +@%s >clock
printf '%s\n' test args clock | "${runner_child[@]}" cpio --quiet --create --format=newc --owner=0:0 -C 65536 >payload.cpio
start_vm run_qemu mem-path=../ram,share=off,readonly=on,rom=off \
  -chardev stdio,id=console -serial null -serial file:status \
  -chardev file,id=payload,path=/dev/null,input-path=payload.cpio \
  -incoming file:../state
wait_vm

# QEMU can exit successfully even if the guest panics before running the test.
result=$'^(0|[1-9][0-9]{0,2})\r?\n$'
if [[ ! -f status ]] || IFS= read -rd '' -n 6 line <status \
  || [[ ! "${line}" =~ ${result} ]] || ((BASH_REMATCH[1] > 255)); then
  bail "x32 guest did not report a valid exit status"
fi
exit "${BASH_REMATCH[1]}"
