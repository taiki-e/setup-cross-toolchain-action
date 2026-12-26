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
  [[ ! -e "${image_dir}/state" ]] || bail 'BSD VM is already prepared'
fi
bus=pci
cpus=2
ram_size=6G
case "${target}" in
  aarch64-unknown-openbsd)
    # OpenBSD 8.0 panics when probing SVE with QEMU's max CPU.
    qemu=("${image_dir}/qemu/bin/qemu-system-aarch64" -machine virt -cpu cortex-a72)
    ;;
  powerpc64-unknown-freebsd | powerpc64le-unknown-freebsd)
    qemu=("${image_dir}/qemu/bin/qemu-system-ppc64"
      -machine "pseries,cap-cfpc=broken,cap-ibs=broken,cap-ccf-assist=off" -cpu power9 -vga none)
    ;;
  powerpc64-unknown-openbsd)
    # PowerNV cannot resume a migrated guest. Boot a fresh VM for each test.
    if [[ "$1" == --prepare ]]; then
      exit 0
    fi
    # Multiple CPUs can trap in the kernel while handling a doorbell.
    cpus=1
    ram_size=3G
    qemu=("${image_dir}/qemu/bin/qemu-system-ppc64" -machine powernv9 -cpu power9)
    ;;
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

snapshot=on
if [[ "$1" == --prepare ]]; then
  snapshot=off
else
  mkdir -- "${tmp}/payload"
  install -m 0755 -- "$1" "${tmp}/payload/test"
  shift
  head -c 2048 /dev/urandom >"${tmp}/payload/random"
  if [[ "${target}" != powerpc64-unknown-openbsd ]]; then
    printf 'run\n' >"${tmp}/status"
  fi
fi
CDPATH='' cd -P -- "${tmp}"
export TMPDIR="${tmp}"
truncate -s 1M status
# Leave room for ISO metadata even for a nearly 4 GiB executable.
payload_size=5G

# Keep guest RAM out of the migration stream. Map the booted RAM file
# privately on restore so each test only faults in the pages it uses.
# https://www.qemu.org/docs/master/system/vm-templating.html
ram="memory-backend-file,id=ram,size=${ram_size}"
if [[ "${target}" == powerpc64-unknown-openbsd ]]; then
  ram=memory-backend-ram,id=ram,size=${ram_size}
elif [[ "${snapshot}" == off ]]; then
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
  -smp "${cpus}"
  -no-reboot
  -no-user-config
  -nic none
)
case "${target}" in
  aarch64-unknown-freebsd | aarch64-unknown-openbsd)
    qemu+=(-bios edk2-aarch64-code.fd -device virtio-scsi-pci
      -drive "if=none,id=cd,format=raw,readonly=on,media=cdrom,file=../root.iso"
      -device "scsi-cd,drive=cd,bootindex=1")
    ;;
  *-freebsd | *-dragonfly) qemu+=(-boot d -cdrom ../root.iso) ;;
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
  powerpc64-unknown-openbsd)
    # OpenBSD/powerpc64 has an AHCI driver but no virtio block driver.
    qemu+=(-kernel ../bsd.mp -device "ich9-ahci,id=ahci"
      -drive "if=none,id=os,file=../root.iso,format=raw,media=cdrom,readonly=on"
      -device "ide-cd,bus=ahci.0,drive=os")
    ;;
  x86_64-unknown-openbsd)
    # Avoid the PC floppy probe that can print to the console during a test.
    qemu+=(-machine q35 -boot d -cdrom ../root.iso)
    ;;
  *) bail "unrecognized target '${target}'" ;;
esac
if [[ "${target}" == powerpc64-unknown-openbsd ]]; then
  qemu+=(
    -drive "if=none,id=result,file=status,format=raw"
    -device "ide-hd,bus=ahci.1,drive=result"
    -drive "if=none,id=payload,file=payload.img,format=raw"
    -device "ide-hd,bus=ahci.2,drive=payload"
  )
elif [[ "${target}" == *-dragonfly ]]; then
  # DragonFly caches the start of an empty virtio disk during boot.
  # Mount a second CD on demand after restore.
  qemu+=(
    -drive "if=none,id=result,file=status,format=raw"
    -device "virtio-blk-pci,drive=result"
    -drive "if=none,id=payload,file=payload.img,media=cdrom,format=raw,readonly=on"
    -device "ide-cd,drive=payload,bus=ide.1,unit=1"
  )
else
  qemu+=(
    -drive "if=none,id=result,file=status,format=raw"
    -device "virtio-blk-${bus},drive=result"
    -drive "if=none,id=payload,file=payload.img,format=raw,readonly=on"
    -device "virtio-blk-${bus},drive=payload"
  )
fi
if [[ "${target}" == *-netbsd ]]; then
  qemu+=(-device "virtio-rng-${bus}")
fi

# The EFI and PowerNV boot paths do not pass the root CD's device ID.
serial=(-serial file:boot.log)
case "${target}:${snapshot}" in
  aarch64-unknown-openbsd:off | powerpc64-unknown-openbsd:on)
    mkfifo console.in
    exec 6<>console.in
    serial=(-chardev "file,id=console,path=boot.log,input-path=console.in" -serial chardev:console)
    ;;
esac
wait_for_boot() {
  if [[ -p console.in ]]; then
    until LC_ALL=C grep -aq 'root device:' boot.log 2>/dev/null; do
      kill -0 -- "${vm_pid}" 2>/dev/null || bail 'OpenBSD guest failed to boot'
      sleep 0.1
    done
    printf 'cd0a\r\r' >&6
    exec 6>&-
  fi
  until LC_ALL=C grep -aq '^ready$' status; do
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'BSD guest failed to boot'
    sleep 0.1
  done
}
if [[ "${snapshot}" == off ]]; then
  truncate -s "${payload_size}" payload.img

  # Save a running guest via the QEMU monitor. Only this setup invocation
  # can write the base disk. No QEMU process survives the setup step.
  coproc VM { exec "${qemu[@]}" "${serial[@]}" -qmp stdio; }
  vm_pid=$!
  wait_for_boot
  save_vm BSD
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
  elif [[ "${target}" == *-dragonfly ]]; then
    cat <<'EOF'
# DragonFly requires kern.seedenable for writes to /dev/random.
sysctl -w kern.seedenable=1 >/dev/null || exit 1
cat /mnt/random >/dev/random || exit 1
sysctl -w kern.seedenable=0 >/dev/null || exit 1
EOF
  else
    printf '%s\n' 'cat /mnt/random >/dev/random || exit 1'
  fi
  printf '%s\n' 'export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1'
  # Only restored guests need their clocks reset to the current time.
  if [[ "${target}" != powerpc64-unknown-openbsd ]]; then
    date_flags=-u
    if [[ "${target}" == *-netbsd ]]; then
      date_flags=-nu # Do not contact timed.
    fi
    LC_ALL=C date -u "+date ${date_flags} %Y%m%d%H%M.%S >/dev/null || exit 1"
  fi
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
elif [[ "${target}" == *-dragonfly ]]; then
  # DragonFly logs a Rock Ridge banner on every mount.
  genisoimage -quiet -o payload.img payload
else
  genisoimage -quiet -R -o payload.img payload
fi
truncate -s ">${payload_size}" payload.img
# Keep the timeout process under the same EXIT trap as during setup.
mkfifo qmp.in qmp.out
if [[ "${target}" == powerpc64-unknown-openbsd ]]; then
  "${qemu[@]}" "${serial[@]}" -qmp pipe:qmp </dev/null &
  vm_pid=$!
  wait_for_boot
  # Discard firmware and kernel messages before releasing the test.
  mv -- boot.log console.log
  stream_console "$(($(stat -c %s console.log) + 1))"
  printf 'run\n' | dd of=status bs=512 count=1 conv=sync,notrunc status=none
else
  start_vm "${qemu[@]}" -qmp pipe:qmp -serial stdio -incoming file:../state
fi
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
wait_vm

# Only accept one decimal exit code followed by zero padding from dd.
status=$(head -c 512 status | tr '\0 ' ' x')
if [[ ${#status} -ne 512 || ! "${status}" =~ ^(0|[1-9][0-9]{0,2})$'\n'\ +$ ]] || ((BASH_REMATCH[1] > 255)); then
  bail "BSD guest did not report a valid exit status"
fi
exit "${BASH_REMATCH[1]}"
