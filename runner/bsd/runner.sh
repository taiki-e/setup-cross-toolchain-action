#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

target="${0##*/}"
target="${target%-qemu-system-runner}"
image_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=runner/qemu-system.sh
. "${image_dir}/qemu-system.sh" --
if [[ "$1" == --prepare ]]; then
  [[ ! -e "${image_dir}/state" ]] || bail 'BSD VM is already prepared'
fi
bus=pci
cpus=2
ram_size=6G
case "${target}" in
  aarch64-unknown-openbsd)
    # OpenBSD 8.0 panics when probing SVE with QEMU's max CPU.
    # Threaded tests intermittently get SIGKILL under multi-threaded TCG.
    qemu=("${image_dir}/qemu/bin/qemu-system-aarch64" -machine virt -cpu cortex-a72 -accel "tcg,thread=single")
    ;;
  powerpc64-unknown-freebsd | powerpc64le-unknown-freebsd)
    # Setup discards the snapshot if pSeries repeatedly fails to resume.
    if [[ "$1" != --prepare && ! -s "${image_dir}/state" ]]; then
      cold_boot=1
    fi
    qemu=("${image_dir}/qemu/bin/qemu-system-ppc64"
      -machine "pseries,cap-cfpc=broken,cap-ibs=broken,cap-ccf-assist=off" -cpu power9 -vga none)
    ;;
  powerpc64-unknown-openbsd)
    # PowerNV cannot resume a migrated guest. Boot on first use.
    if [[ "$1" == --prepare ]]; then
      exit 0
    fi
    cold_boot=1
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
      cpu=host
      if [[ "${target}" == x86_64-unknown-dragonfly ]]; then
        # DragonFly 6.4.2 writes MSR_SPEC_CTRL at boot even if the value
        # is zero. Hide the AMD IBRS and STIBP flags that trigger this
        # write, which can fault under nested KVM.
        # https://github.com/DragonFlyBSD/DragonFlyBSD/blob/54d7118100cb99b741fe92cfd8d542c623b6f8d0/sys/platform/pc64/x86_64/vm_machdep.c#L576-L579
        cpu+=,ibrs=off,amd-stibp=off,stibp-always-on=off
      fi
      qemu+=(-accel kvm -cpu "${cpu}")
    else
      qemu+=(-accel tcg -cpu max)
    fi
    ;;
  *) bail "unrecognized target '${target}'" ;;
esac

reuse=''
snapshot=on
if [[ "$1" == --prepare ]]; then
  snapshot=off
else
  # Match the accelerator selected during setup, even if access to KVM changed.
  if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${BSD_REUSE_VM:-1}" == 1 && ! -f "${image_dir}/kvm" ]]; then
    reuse=1
  fi
  # Pin the executable in case Cargo replaces it while we wait.
  exec 5<"$1"
  shift
fi
init_run "${reuse:+BSD}"
if [[ "${snapshot}" == on ]]; then
  mkdir -- "${tmp}/payload"
  head -c 2048 /dev/urandom >"${tmp}/payload/random"
  if [[ -z "${cold_boot}" ]]; then
    printf 'run\n' >"${tmp}/status"
  fi
fi
export TMPDIR="${tmp}"
truncate -s 1M status
# Leave room for ISO metadata even for a nearly 4 GiB executable.
payload_size=5G

# Keep guest RAM out of the migration stream. Map the booted RAM file
# privately on restore so each test only faults in the pages it uses.
# https://www.qemu.org/docs/master/system/vm-templating.html
ram="memory-backend-file,id=ram,size=${ram_size}"
if [[ -n "${cold_boot}" ]]; then
  ram=memory-backend-ram,id=ram,size=${ram_size}
elif [[ "${snapshot}" == off ]]; then
  ram+=,mem-path=ram,share=on
else
  ram+=,mem-path=../ram,share=off,readonly=on,rom=off
fi
if [[ -z "${reuse}" ]]; then
  qemu=(run_timeout 10m "${qemu[@]}")
fi
qemu=("${qemu[@]}"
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
  local deadline=$((SECONDS + 600))
  if [[ -p console.in ]]; then
    until LC_ALL=C grep -aq 'root device:' boot.log 2>/dev/null; do
      ((SECONDS < deadline)) || bail 'BSD guest timed out during boot'
      kill -0 -- "${vm_pid}" 2>/dev/null || bail 'OpenBSD guest failed to boot'
      sleep 0.1
    done
    printf 'cd0a\r\r' >&6
    exec 6>&-
  fi
  until LC_ALL=C grep -aq '^ready$' status; do
    ((SECONDS < deadline)) || bail 'BSD guest timed out during boot'
    kill -0 -- "${vm_pid}" 2>/dev/null || bail 'BSD guest failed to boot'
    sleep 0.1
  done
}
if [[ "${snapshot}" == off ]]; then
  truncate -s "${payload_size}" payload.img

  # Save a running guest via the QEMU monitor. Only this setup invocation
  # can write the base disk. No QEMU process survives the setup step.
  coproc VM { "${qemu[@]}" "${serial[@]}" -qmp stdio; }
  vm_pid=$!
  wait_for_boot
  save_vm BSD
  exit 0
fi

make_ffs() {
  # NetBSD's MICROVM kernel does not include the ISO 9660 driver.
  "${runner_child[@]}" /usr/sbin/makefs -t ffs -B little -M 1m "${tmp}/payload.img" "${tmp}/payload" >/dev/null
}

# Run the image builder directly so it receives the parent death
# signal even on the left side of a pipeline.
make_iso=("${runner_child[@]}" genisoimage -quiet)
if [[ "${target}" != *-dragonfly ]]; then
  # DragonFly logs a Rock Ridge banner on every mount.
  make_iso+=(-R)
fi
make_iso+=("${tmp}/payload")

paused=''
if [[ -n "${reuse}" ]]; then
  start_guest 1M
fi
# Stage only once the watcher can clean up an interrupted copy.
stage_test "${tmp}/payload/test" 9>&-

{
  cat <<'EOF'
#!/bin/sh
CDPATH='' cd -P -- /tmp
EOF
  if [[ -n "${paused}" ]]; then
    : # The running guest was already seeded.
  elif [[ "${target}" == *-freebsd ]]; then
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
cat -- /mnt/random >/dev/random || exit 1
sysctl -w kern.seedenable=0 >/dev/null || exit 1
EOF
  else
    printf '%s\n' 'cat /mnt/random >/dev/random || exit 1'
  fi
  printf '%s\n' 'export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1'
  # Reset the guest clock after restoring or resuming a paused guest.
  if [[ -z "${cold_boot}" || -n "${paused}" ]]; then
    date_flags=-u
    if [[ "${target}" == *-netbsd ]]; then
      date_flags=-nu # Do not contact timed.
    fi
    LC_ALL=C date -u "+date ${date_flags} %Y%m%d%H%M.%S >/dev/null || exit 1"
    if [[ -n "${reuse}" && "${target}" == *-freebsd ]]; then
      # FreeBSD date records each clock adjustment in the writable /var.
      printf '%s\n' 'rm -f /var/log/utx.log || exit 1'
    fi
  fi
  # Quote each argument for the guest's /bin/sh, including empty arguments.
  printf 'exec /mnt/test'
  for arg in "$@"; do
    printf " '%s'" "${arg//\'/\'\\\'\'}"
  done
  printf '\n'
} >"${tmp}/payload/run.sh"
if [[ -n "${reuse}" ]]; then
  # Check the request ID on both disks to reject stale mounts and results.
  # Store the ID inside a file so plain ISO 9660 cannot change its case.
  printf '%s\n' "${request}" >"${tmp}/payload/id"
  if [[ "${target}" == *-netbsd ]]; then
    make_ffs
    "${runner_child[@]}" dd if="${tmp}/payload.img" of=payload.img bs=1M conv=notrunc status=none
  else
    "${make_iso[@]}" | "${runner_child[@]}" dd of=payload.img bs=1M conv=notrunc status=none
  fi
  run_guest
fi
if [[ "${target}" == *-netbsd ]]; then
  make_ffs
else
  "${make_iso[@]}" >payload.img
fi
truncate -s ">${payload_size}" payload.img
# Keep the timeout process under the same EXIT trap as during setup.
mkfifo qmp.in qmp.out
if [[ -n "${cold_boot}" ]]; then
  "${qemu[@]}" "${serial[@]}" -qmp pipe:qmp </dev/null &
  vm_pid=$!
  wait_for_boot
  # Discard firmware and kernel messages before releasing the test.
  mv -- boot.log console.log
  stream_console "$(($(stat -c %s console.log) + 1))"
  printf 'run\n' | "${runner_child[@]}" dd of=status bs=512 count=1 conv=sync,notrunc status=none
else
  start_vm "${qemu[@]}" -qmp pipe:qmp -serial stdio -incoming file:../state
fi
wait_vm_status BSD
