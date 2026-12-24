#!/bin/busybox sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -e
/bin/busybox mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
/bin/busybox mount -t proc proc /proc
export LD_LIBRARY_PATH=/libx32
export CI=true GITHUB_ACTIONS=true RUST_BACKTRACE=1 RUST_TEST_THREADS=1

# Return the program's exit status on a separate serial port from its output.
/bin/busybox xargs -0 -s 2097152 /bin/busybox sh -c '/test "$@"; echo "$?" >/dev/ttyS1' sh </args
/bin/busybox poweroff -f
