#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

target="${0##*/}"
target="${target%-qemu-system-runner}"
image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=runner/qemu-system.sh
. "${image_dir}/qemu-system.sh" --

reuse=''
if [[ "$1" == --prepare ]]; then
  [[ ! -e "${image_dir}/state" ]] || bail 'illumos VM is already prepared'
  snapshot=off
  if [[ "${target}" == x86_64-* && "$(uname -m)" == x86_64 && -r /dev/kvm && -w /dev/kvm ]]; then
    touch -- "${image_dir}/kvm"
  fi
else
  snapshot=on
  if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${ILLUMOS_REUSE_VM:-1}" == 1 && ! -f "${image_dir}/kvm" && ! -f "${image_dir}/fresh" ]]; then
    reuse=1
  fi
  # Pin the executable in case Cargo replaces it while we wait.
  exec 5<"$1"
  shift
fi
init_run "${reuse:+illumos}"
export TMPDIR="${tmp}"

case "${target}" in
  x86_64-unknown-illumos)
    libs=(libgcc_s.so.1 libssp.so.0 libsendfile.so.1 liblgrp.so.1)
    ram_size=2G
    qemu=("${image_dir}/qemu/bin/qemu-system-x86_64" -nodefaults -rtc clock=vm
      -drive "file=status,format=raw,if=virtio"
      -drive "file=payload.img,format=raw,if=virtio,readonly=on")
    # The saved RAM already contains the kernel and the 167 MiB miniroot.
    if [[ "${snapshot}" == off ]]; then
      qemu+=(-kernel ../platform/i86pc/kernel/amd64/unix -initrd ../miniroot -append '-B console=ttya')
    fi
    if [[ -f ../kvm ]]; then
      # On Zen 5, OmniOS tries to mask RDSEED via an MSR that KVM may not
      # emulate. Hide the feature up front to avoid a double fault at boot.
      # https://github.com/illumos/illumos-gate/blob/e9ca1bbb26cad8329c3ee8858b7c5482600f15e8/usr/src/uts/intel/os/cpuid.c#L3175-L3230
      qemu+=(-accel kvm -cpu "host,rdseed=off")
    else
      # illumos ignores AVX support on AMD CPUs older than family 15.
      # Use family 23 (Zen) instead of TCG's default family 6.
      # https://github.com/illumos/illumos-gate/blob/e9ca1bbb26cad8329c3ee8858b7c5482600f15e8/usr/src/uts/intel/os/cpuid.c#L4088-L4093
      qemu+=(-accel tcg -cpu "max,family=23")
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
if [[ -z "${reuse}" ]]; then
  qemu=(run_timeout 10m "${qemu[@]}")
fi
qemu=("${qemu[@]}"
  -display none -monitor none -no-user-config -no-reboot -nic none
  -smp 2 -m "${ram_size}" -object "${ram}" -machine memory-backend=ram
  -global migration.x-ignore-shared=on)
# Both disks must keep the same size across migration. The guest reads
# its setup script from the status disk before overwriting the first sector.
if [[ "${snapshot}" == off ]]; then
  # Guests that always run in isolation can initialize a writable root.
  if [[ -f ../kvm || "${RUNNER_ENVIRONMENT:-}" != github-hosted || "${ILLUMOS_REUSE_VM:-1}" != 1 ]]; then
    touch -- ../fresh
    libs+=(fresh)
  fi
  "${runner_child[@]}" tar --format=ustar --owner=0 --group=0 -cf status -C .. init.sh "${libs[@]}"
  truncate -s 32M status
  truncate -s 5G payload.img
  coproc VM { "${qemu[@]}" -serial file:boot.log -qmp stdio; }
  vm_pid=$!
  until LC_ALL=C grep -aq '^ready$' status; do
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'illumos guest failed to boot'
    sleep 0.1
  done
  save_vm illumos
  exit 0
fi

if [[ -n "${reuse}" ]]; then
  start_guest 32M
fi
# Stage only once the watcher can clean up an interrupted copy.
stage_test "${tmp}/test" 9>&-
head -c 2048 /dev/urandom >"${tmp}/random"
{
  echo 'export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1'
  echo 'cat random >/dev/random || exit 1'
  LC_ALL=C date -u '+date -u %m%d%H%M%Y.%S >/dev/null || exit 1'
  printf 'exec ./test'
  for arg in "$@"; do
    printf " '%s'" "${arg//\'/\'\\\'\'}"
  done
  printf '\n'
} >"${tmp}/run.sh"
if [[ -n "${reuse}" ]]; then
  printf '%s\n' "${request}" >"${tmp}/id"
  "${runner_child[@]}" tar --format=ustar --owner=0 --group=0 -cf - -C "${tmp}" id run.sh random test \
    | "${runner_child[@]}" dd of=payload.img bs=1M conv=notrunc status=none
  run_guest
fi
"${runner_child[@]}" tar --format=ustar --owner=0 --group=0 -cf payload.img run.sh random test
truncate -s '>5G' payload.img
printf 'run\n' >status
truncate -s 32M status
mkfifo qmp.in qmp.out
start_vm "${qemu[@]}" -qmp pipe:qmp -serial stdio -incoming file:../state
wait_vm_status illumos
