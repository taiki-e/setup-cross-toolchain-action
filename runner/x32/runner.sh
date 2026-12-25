#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

bail() {
  printf >&2 'error: %s\n' "$*"
  exit 1
}

image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d -- "${image_dir}/run.XXXXXXXXXX")
trap -- 'rm -rf -- "${tmp:?}"' EXIT
install -m 0755 -- "$1" "${tmp}/test"
shift
CDPATH='' cd -P -- "${tmp}"
if [[ $# -gt 0 ]]; then
  printf '%s\0' "$@"
fi >args

# Linux accepts concatenated initramfs archives. Keep the base image read-only
# so concurrent Cargo invocations can use the same runner.
{
  cat -- "${image_dir}/initrd.gz"
  printf '%s\n' test args | cpio --quiet --create --format=newc --owner=0:0 | gzip -1
} >initrd.gz

if [[ "$(uname -m)" == x86_64 && -r /dev/kvm && -w /dev/kvm ]]; then
  cpu=(-accel kvm -cpu host)
else
  cpu=(-accel tcg -cpu max)
fi

timeout --foreground -k 10s 6m "${image_dir}/qemu/bin/qemu-system-x86_64" \
  -display none \
  -monitor none \
  -serial stdio \
  -serial file:status \
  "${cpu[@]}" \
  -m 6G \
  -smp 2 \
  -no-reboot \
  -no-user-config \
  -nic none \
  -kernel "${image_dir}/linux" \
  -initrd initrd.gz \
  -append 'console=ttyS0 rdinit=/init syscall.x32=y random.trust_cpu=on panic=-1 quiet'

# QEMU can exit successfully even if the guest panics before running the test.
result=$'^(0|[1-9][0-9]{0,2})\r?\n$'
if [[ ! -f status ]] || IFS= read -rd '' -n 6 line <status \
  || [[ ! "${line}" =~ ${result} ]] || ((BASH_REMATCH[1] > 255)); then
  bail "x32 guest did not report a valid exit status"
fi
exit "${BASH_REMATCH[1]}"
