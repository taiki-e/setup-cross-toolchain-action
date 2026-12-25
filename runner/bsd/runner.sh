#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

bail() {
  printf >&2 'error: %s\n' "$*"
  exit 1
}

target="${0##*/}"
target="${target%-qemu-system-runner}"
image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
if [[ "$1" == --prepare ]]; then
  [[ ! -e "${image_dir}/state" ]] || bail 'BSD VM is already prepared'
fi
bus=pci
case "${target}" in
  aarch64-*)
    qemu=("${image_dir}/qemu/bin/qemu-system-aarch64" -machine virt -cpu max)
    ;;
  i686-* | x86_64-*)
    qemu=("${image_dir}/qemu/bin/qemu-system-x86_64")
    # Migration requires the same CPU and accelerator on every restore.
    if [[ "$1" == --prepare && "$(uname -m)" == x86_64 && -r /dev/kvm && -w /dev/kvm ]]; then
      touch -- "${image_dir}/kvm"
    fi
    if [[ -f "${image_dir}/kvm" ]]; then
      qemu+=(-accel kvm -cpu host)
    else
      qemu+=(-accel tcg -cpu max)
    fi
    ;;
  *) bail "unrecognized target '${target}'" ;;
esac

tmp=$(mktemp -d -- "${image_dir}/run.XXXXXXXXXX")
vm_pid=''
# shellcheck disable=SC2329 # false positive
cleanup() {
  if [[ -n "${vm_pid}" ]]; then
    kill -- "${vm_pid}" 2>/dev/null || true
    wait "${vm_pid}" 2>/dev/null || true
    if [[ -f "${tmp}/boot.log" ]]; then
      cat -- "${tmp}/boot.log" >&2 || true
    fi
  fi
  rm -rf -- "${tmp:?}"
}
trap -- cleanup EXIT
snapshot=on
if [[ "$1" == --prepare ]]; then
  snapshot=off
else
  mkdir -- "${tmp}/payload"
  install -m 0755 -- "$1" "${tmp}/payload/test"
  shift
  head -c 2048 /dev/urandom >"${tmp}/payload/random"
  printf 'run\n' >"${tmp}/status"
fi
CDPATH='' cd -P -- "${tmp}"
export TMPDIR="${tmp}"
truncate -s 1M status
# Leave room for ISO metadata even for a nearly 4 GiB executable.
payload_size=5G

# Keep guest RAM out of the migration stream. Map the booted RAM file
# privately on restore so each test only faults in the pages it uses.
# https://www.qemu.org/docs/master/system/vm-templating.html
ram_size=6G
ram="memory-backend-file,id=ram,size=${ram_size}"
if [[ "${snapshot}" == off ]]; then
  ram+=,mem-path=ram,share=on
else
  ram+=,mem-path=../ram,share=off,readonly=on,rom=off
fi
qemu=(timeout --foreground -k 10s 10m "${qemu[@]}"
  -display none
  -monitor none
  -m "${ram_size}"
  -object "${ram}"
  -machine memory-backend=ram
  -global migration.x-ignore-shared=on
  -smp 2
  -no-reboot
  -no-user-config
  -nic none
)
case "${target}" in
  *-freebsd)
    if [[ "${target}" == aarch64-* ]]; then
      qemu+=(-bios edk2-aarch64-code.fd)
    fi
    qemu+=(
      -drive "if=none,id=os,file=../disk.qcow2,format=qcow2,snapshot=${snapshot}"
      -device "virtio-blk-pci,drive=os"
      -drive "if=none,id=seed,file=../seed.iso,format=raw,readonly=on"
      -device "virtio-blk-pci,drive=seed"
    )
    ;;
  *-netbsd)
    case "${target}" in
      x86_64-*)
        # The MICROVM kernel uses virtio over MMIO instead of PCI.
        bus=device
        qemu+=(-machine "microvm,x-option-roms=off,rtc=on,acpi=off,pic=off"
          -global virtio-mmio.force-legacy=false -append 'root=ld0a console=com -z')
        ;;
      aarch64-*) qemu+=(-append 'root=ld4a -z') ;;
    esac
    qemu+=(
      -kernel ../netbsd
      -drive "if=none,id=os,file=../disk,format=raw,snapshot=${snapshot}"
      -device "virtio-blk-${bus},drive=os"
    )
    ;;
  *-openbsd)
    # Avoid the PC floppy probe that can print to the console during a test.
    qemu+=(-machine q35 -boot d -cdrom ../root.iso)
    ;;
  *) bail "unrecognized target '${target}'" ;;
esac
qemu+=(
  -drive "if=none,id=result,file=status,format=raw"
  -device "virtio-blk-${bus},drive=result"
  -drive "if=none,id=payload,file=payload.img,format=raw,readonly=on"
  -device "virtio-blk-${bus},drive=payload"
)
if [[ "${target}" == *-netbsd ]]; then
  qemu+=(-device "virtio-rng-${bus}")
fi

if [[ "${snapshot}" == off && "${target}" == *-freebsd ]]; then
  # nuageinit runs bootcmd before networking. Wait for the per-test disk
  # before mounting the ISO so no test data is cached in the saved VM.
  mkdir -- seed
  printf 'instance-id: test\nlocal-hostname: test\n' >seed/meta-data
  cat >seed/user-data <<'EOF'
#cloud-config
bootcmd:
  - /bin/sh /media/nuageinit/boot.sh
EOF
  cat >seed/boot.sh <<'EOF'
#!/bin/sh
exec >/dev/console 2>&1 </dev/null
printf 'ready\n' | dd of=/dev/vtbd2 bs=512 count=1 conv=sync status=none || /sbin/reboot -nq
while [ "$(dd if=/dev/vtbd2 bs=512 count=1 status=none | tr -d '\000')" != run ]; do
  sleep 0.01
done
result=error
if mount_cd9660 /dev/vtbd3 /mnt; then
  /bin/sh /mnt/run.sh
  result=$?
fi
printf '%s\n' "${result}" | dd of=/dev/vtbd2 bs=512 count=1 conv=sync status=none || /sbin/reboot -nq
exec sleep 600
EOF
  genisoimage -quiet -R -V cidata -o ../seed.iso seed
fi
if [[ "${snapshot}" == off ]]; then
  truncate -s "${payload_size}" payload.img

  # Save a running guest via the QEMU monitor. Only this setup invocation
  # can write the base disk. No QEMU process survives the setup step.
  coproc VM { exec "${qemu[@]}" -serial file:boot.log -qmp stdio; }
  vm_pid=$!
  until LC_ALL=C grep -aq '^ready$' status; do
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'BSD guest failed to boot'
    sleep 0.1
  done
  printf '%s\n' \
    '{"execute":"qmp_capabilities"}' \
    '{"execute":"migrate-set-capabilities","arguments":{"capabilities":[{"capability":"events","state":true}]}}' \
    '{"execute":"migrate","arguments":{"uri":"file:state"}}' >&"${VM[1]}"
  while true; do
    LC_ALL=C IFS= read -r line || bail 'BSD VM exited before saving state'
    case "${line}" in
      *'"error":'*) bail "could not save BSD VM: ${line}" ;;
      *'"event": "MIGRATION"'*)
        case "${line}" in
          *'"status": "completed"'*) break ;;
          *'"status": "failed"'* | *'"status": "cancelled"'*) bail "could not save BSD VM: ${line}" ;;
        esac
        ;;
    esac
  done <&"${VM[0]}"
  printf '%s\n' '{"execute":"quit"}' >&"${VM[1]}"
  wait "${vm_pid}"
  vm_pid=''
  [[ -s ram && -s state ]] || bail 'QEMU did not save the BSD VM'
  # Reclaim zero pages touched during boot if the filesystem supports it.
  fallocate -d ram 2>/dev/null || true
  # Only publish the ready marker after the RAM file is in place.
  mv -T -- ram ../ram
  mv -T -- state ../state
  exit 0
fi

{
  cat <<'EOF'
#!/bin/sh
CDPATH='' cd -P -- /tmp
EOF
  if [[ "${target}" == *-freebsd ]]; then
    cat <<'EOF'
# Restores share the initial kernel state. Feed all 32 FreeBSD random
# pools with separate writes and allow the 100 ms reseed interval to pass.
dd if=/mnt/random of=/dev/random bs=32 status=none || exit 1
sleep 0.11
dd if=/dev/random of=/dev/null bs=1 count=1 status=none || exit 1
EOF
  else
    printf '%s\n' 'cat /mnt/random >/dev/random || exit 1'
  fi
  printf '%s\n' 'export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1'
  # The saved guest clock would otherwise keep returning the setup time.
  date_flags=-u
  if [[ "${target}" == *-netbsd ]]; then
    date_flags=-nu # Do not contact timed.
  fi
  LC_ALL=C date -u "+date ${date_flags} %Y%m%d%H%M.%S >/dev/null || exit 1"
  # Quote each argument for the guest's /bin/sh, including empty arguments.
  printf 'exec /mnt/test'
  for arg in "$@"; do
    printf " '%s'" "${arg//\'/\'\\\'\'}"
  done
  printf '\n'
} >payload/run.sh
if [[ "${target}" == *-netbsd ]]; then
  # NetBSD's MICROVM kernel does not include the ISO 9660 driver.
  /usr/sbin/makefs -t ffs -B little -M 1m payload.img payload >/dev/null
else
  genisoimage -quiet -R -o payload.img payload
fi
truncate -s ">${payload_size}" payload.img
# Keep the timeout process under the same EXIT trap as during setup.
mkfifo qmp.in qmp.out
"${qemu[@]}" -qmp pipe:qmp -serial stdio -incoming file:../state &
vm_pid=$!
# Stop the disposable VM once the guest has written its result. This
# avoids waiting for shutdown and a virtio disk flush panic on NetBSD.
while kill -0 -- "${vm_pid}" 2>/dev/null; do
  if LC_ALL=C IFS= read -r line <status && [[ "${line}" != run ]]; then
    printf '%s\n' '{"execute":"qmp_capabilities"}' '{"execute":"quit"}' 1<>qmp.in
    break
  fi
  # Wait without spawning sleep on every poll. Open both FIFOs read/write
  # so that a concurrent QEMU exit cannot block the runner in open().
  LC_ALL=C IFS= read -r -t 0.02 _ || true
done <>qmp.out
wait "${vm_pid}"
vm_pid=''

# Only accept one decimal exit code followed by zero padding from dd.
status=$(head -c 512 status | tr '\0 ' ' x')
if [[ ${#status} -ne 512 || ! "${status}" =~ ^(0|[1-9][0-9]{0,2})$'\n'\ +$ ]] || ((BASH_REMATCH[1] > 255)); then
  bail "BSD guest did not report a valid exit status"
fi
exit "${BASH_REMATCH[1]}"
