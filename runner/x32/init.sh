#!/bin/busybox sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -e
/bin/busybox mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
/bin/busybox mount -t proc proc /proc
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
/bin/busybox xargs -0 -s 2097152 /bin/busybox sh -c '/test "$@"; echo "$?" >/dev/ttyS1' sh </args
/bin/busybox poweroff -f
