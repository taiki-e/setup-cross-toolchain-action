#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=runner/qemu-system.sh
. "${image_dir}/qemu-system.sh"

# Keep RAM out of the migration stream. Each restore uses a private
# copy-on-write mapping of the same booted Linux guest.
run_qemu() {
  local ram_size=6G cpu=(-accel tcg -cpu max)
  if [[ -f ../kvm ]]; then
    cpu=(-accel kvm -cpu host)
  fi
  local ram="$1"
  shift
  exec timeout --foreground -k 10s 6m ../qemu/bin/qemu-system-x86_64 \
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
    -smp 2 \
    -no-reboot \
    -no-user-config \
    -nic none \
    -kernel ../linux \
    -initrd ../initrd.gz \
    -append 'console=ttyS0 rdinit=/init syscall.x32=y random.trust_cpu=on panic=-1 quiet' \
    "$@"
}

# Boot only when the runner is used. Concurrent doctests may race here.
prepare() {
  local line
  # Let the EXIT trap stop a waiter if Cargo cancels a parallel test.
  flock 9 &
  vm_pid=$!
  wait "${vm_pid}"
  vm_pid=''
  [[ ! -s ../state ]] || return 0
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
    run_qemu mem-path=ram,share=on -serial file:boot.log -serial file:ready \
      -chardev pipe,id=payload,path=payload -qmp stdio
  }
  vm_pid=$!
  until LC_ALL=C IFS= read -r line <ready; do
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'x32 guest failed to boot'
    sleep 0.05
  done
  [[ "${line%$'\r'}" == ready ]] || bail 'x32 guest failed to boot'
  save_vm x32
}

install -m 0755 -- "$1" "${tmp}/test"
shift
CDPATH='' cd -P -- "${tmp}"
if [[ $# -gt 0 ]]; then
  printf '%s\0' "$@"
fi >args

if [[ ! -s ../state ]]; then
  prepare 9>>../lock
fi
date -u +@%s >clock
printf '%s\n' test args clock | cpio --quiet --create --format=newc --owner=0:0 >payload.cpio
start_vm run_qemu mem-path=../ram,share=off,readonly=on,rom=off \
  -serial stdio -serial file:status \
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
