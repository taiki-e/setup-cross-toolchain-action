#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/sbin:/bin:/usr/sbin:/usr/bin
exec >/dev/console 2>&1 </dev/null

mount_tmpfs dummy /tmp || reboot -nq
chmod 1777 /tmp || reboot -nq
hostname localhost || reboot -nq
ifconfig lo0 inet 127.0.0.1/8 || reboot -nq
printf 'ready\n' | dd of=/dev/vbd0 bs=512 count=1 conv=sync 2>/dev/null || reboot -nq
while [ "$(dd if=/dev/vbd0 bs=512 count=1 2>/dev/null | tr -d '\000')" != run ]; do
  sleep 0.01
done
result=error
if mount_cd9660 /dev/cd1 /mnt; then
  /bin/sh /mnt/run.sh
  result=$?
fi
printf '%s\n' "${result}" | dd of=/dev/vbd0 bs=512 count=1 conv=sync 2>/dev/null || reboot -nq
exec sleep 600
