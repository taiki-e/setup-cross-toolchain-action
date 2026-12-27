#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/sbin:/bin:/usr/sbin:/usr/bin
exec >/dev/console 2>&1 </dev/null

# The root CD is read-only. Provide a private writable directory for tests.
mount_mfs -s 1G -o nosuid,nodev swap /tmp || reboot -nq
hostname localhost || reboot -nq
ifconfig lo0 inet 127.0.0.1 || reboot -nq
exec /bin/sh /etc/serve.sh openbsd /dev/rsd0c /dev/sd1c /tmp
