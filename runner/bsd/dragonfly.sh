#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/sbin:/bin:/usr/sbin:/usr/bin
exec >/dev/console 2>&1 </dev/null

mount_tmpfs dummy /tmp || reboot -nq
chmod 1777 /tmp || reboot -nq
hostname localhost || reboot -nq
ifconfig lo0 inet 127.0.0.1/8 || reboot -nq
exec /bin/sh /etc/serve.sh dragonfly /dev/vbd0 /dev/cd1 /tmp
