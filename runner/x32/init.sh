#!/bin/busybox sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -e
/bin/busybox mount -t devtmpfs devtmpfs /dev
# The virtio console and payload ports can appear asynchronously.
until test -c /dev/hvc0 && test -c /dev/vport0p1; do
  /bin/busybox sleep 0.01
done
exec </dev/console >/dev/console 2>&1
/bin/busybox stty -opost
/bin/busybox mount -t proc proc /proc
/bin/busybox ip link set lo up
export LD_LIBRARY_PATH=/libx32
export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1

# Open the port before the host saves the VM. The restored guest gets
# a fresh archive and a new VM generation ID for the kernel RNG.
exec 3</dev/vport0p1
echo ready >/dev/ttyS1
/bin/busybox cpio -i --quiet <&3
exec 3<&-
LC_ALL=C IFS= read -r now </clock
/bin/busybox date -u -s "${now}" >/dev/null

# Return the program's exit status on a separate serial port from its output.
exec </args
if [[ -s /args ]]; then
  # The first item becomes $0. Stop xargs on a partial batch so it
  # cannot run the test more than once with different arguments.
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  /bin/busybox xargs -0 -s 2097152 /bin/busybox sh -c '
    if [ "$#" != "$0" ]; then
      echo "x32 guest argument list too long" >&2
      exit 255
    fi
    /test "$@"
    echo "$?" >/dev/ttyS1
  ' || true
else
  # Avoid starting xargs and a second shell for each doctest.
  result=0
  /test || result=$?
  echo "${result}" >/dev/ttyS1
fi
# Keep the kernel's power-off message out of the program's output.
echo 0 >/proc/sys/kernel/printk || true
/bin/busybox poweroff -f
