#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

target="${0##*/}"
target="${target%-qemu-system-runner}"
image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=runner/qemu-system.sh
. "${image_dir}/qemu-system.sh"

if [[ "$1" == --prepare ]]; then
  [[ ! -e "${image_dir}/state" ]] || bail 'illumos VM is already prepared'
  snapshot=off
  if [[ "${target}" == x86_64-* && "$(uname -m)" == x86_64 && -r /dev/kvm && -w /dev/kvm ]]; then
    touch -- "${image_dir}/kvm"
  fi
else
  snapshot=on
  install -m 0755 -- "$1" "${tmp}/test"
  shift
fi
CDPATH='' cd -P -- "${tmp}"
export TMPDIR="${tmp}"

case "${target}" in
  x86_64-unknown-illumos)
    libs=(libgcc_s.so.1 libssp.so.0 libsendfile.so.1 liblgrp.so.1)
    ram_size=2G
    qemu=(../qemu/bin/qemu-system-x86_64 -nodefaults -rtc clock=vm
      -kernel ../platform/i86pc/kernel/amd64/unix -initrd ../miniroot -append '-B console=ttya'
      -drive "file=status,format=raw,if=virtio"
      -drive "file=payload,format=raw,if=virtio,readonly=on")
    if [[ -f ../kvm ]]; then
      qemu+=(-accel kvm -cpu host)
    else
      qemu+=(-accel tcg -cpu max)
    fi
    ;;
  *) bail "unrecognized target '${target}'" ;;
esac

ram="memory-backend-file,id=ram,size=${ram_size}"
if [[ "${snapshot}" == off ]]; then
  ram+=,mem-path=ram,share=on
else
  ram+=,mem-path=../ram,share=off,readonly=on,rom=off
fi
qemu=(timeout --foreground -k 10s 10m "${qemu[@]}"
  -display none -monitor none -no-user-config -no-reboot -nic none
  -smp 2 -m "${ram_size}" -object "${ram}" -machine memory-backend=ram
  -global migration.x-ignore-shared=on)
# Both disks must keep the same size across migration. The guest reads
# its setup script from the status disk before overwriting the first sector.
if [[ "${snapshot}" == off ]]; then
  tar --format=ustar --owner=0 --group=0 -cf status -C .. init.sh "${libs[@]}"
  truncate -s 32M status
  truncate -s 5G payload
  coproc VM { exec "${qemu[@]}" -serial file:boot.log -qmp stdio; }
  vm_pid=$!
  until LC_ALL=C grep -aq '^ready$' status; do
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'illumos guest failed to boot'
    sleep 0.1
  done
  save_vm illumos
  exit 0
fi

head -c 2048 /dev/urandom >random
{
  echo 'export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1'
  echo 'cat random >/dev/random || exit 1'
  LC_ALL=C date -u '+date -u %m%d%H%M%Y.%S >/dev/null || exit 1'
  printf 'exec ./test'
  for arg in "$@"; do
    printf " '%s'" "${arg//\'/\'\\\'\'}"
  done
  printf '\n'
} >run.sh
tar --format=ustar --owner=0 --group=0 -cf payload run.sh random test
truncate -s '>5G' payload
printf 'run\n' >status
truncate -s 32M status
mkfifo qmp.in qmp.out
start_vm "${qemu[@]}" -qmp pipe:qmp -serial stdio -incoming file:../state
wait_vm_status illumos
