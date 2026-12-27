#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/sbin:/bin:/usr/sbin:/usr/bin
exec >/dev/console 2>&1 </dev/null

# ld0 through ld3 are reserved for SD cards in the evbarm GENERIC64 kernel.
case "$(uname -m)" in
  amd64)
    status=/dev/rld1d
    payload=/dev/ld2d
    ;;
  evbarm)
    status=/dev/rld5c
    payload=/dev/ld6c
    ;;
  *) reboot -nq ;;
esac

mount -t tmpfs tmpfs /tmp || reboot -nq
ifconfig lo0 inet 127.0.0.1 || reboot -nq
exec /bin/sh /etc/serve.sh netbsd "${status}" "${payload}" /tmp
