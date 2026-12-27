#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/sbin:/bin:/usr/sbin:/usr/bin
exec >/dev/console 2>&1 </dev/null

mount -t tmpfs -o mode=1777 tmpfs /tmp || reboot -nq
mount -t tmpfs -o mode=0700 tmpfs /root || reboot -nq
mount -t tmpfs tmpfs /var || reboot -nq
mkdir -- /var/log /var/run /var/tmp || reboot -nq
chmod 1777 /var/tmp || reboot -nq
export HOME=/root
hostname test || reboot -nq
ifconfig lo0 inet 127.0.0.1/8 || reboot -nq

# pSeries enumerates the two virtio disks in reverse order.
case "$(uname -m)" in
  powerpc)
    status=/dev/vtbd1
    payload=/dev/vtbd0
    ;;
  *)
    status=/dev/vtbd0
    payload=/dev/vtbd1
    ;;
esac
exec /bin/sh /etc/serve.sh freebsd "${status}" "${payload}" /tmp /root /var /var/log /var/run /var/tmp
