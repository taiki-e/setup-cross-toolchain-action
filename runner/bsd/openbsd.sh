#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/sbin:/bin:/usr/sbin:/usr/bin
exec >/dev/console 2>&1 </dev/null

# The root CD is read-only. Provide a private writable directory for tests.
mount_mfs -s 1G -o nosuid,nodev swap /tmp || reboot -nq
hostname localhost || reboot -nq
ifconfig lo0 inet 127.0.0.1 || reboot -nq
printf 'ready\n' | dd of=/dev/rsd0c bs=512 count=1 conv=sync status=none || reboot -nq
while [ "$(dd if=/dev/rsd0c bs=512 count=1 status=none | tr -d '\000')" != run ]; do
  sleep 0.01
done
result=error
if mount_cd9660 /dev/sd1c /mnt; then
  /bin/sh /mnt/run.sh
  result=$?
fi
printf '%s\n' "${result}" | dd of=/dev/rsd0c bs=512 count=1 conv=sync status=none || reboot -nq
exec sleep 600
