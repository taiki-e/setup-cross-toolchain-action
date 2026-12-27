#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
# The host writes a request to the status disk after staging the test image.
os=$1
status=$2
payload=$3
shift 3
report() {
  printf '%s\n' "$1" | dd of="${status}" bs=512 count=1 conv=sync 2>/dev/null || reboot -nq
}

# Check mount options as well as directory and device permissions.
# A test can also change the hostname or leave the console in raw mode.
settings() {
  stat -f '%d:%i:%p:%u:%g:%f' "$@" /dev/console /dev/null /dev/zero /dev/random /dev/urandom /dev/tty || return 1
  mount || return 1
  hostname || return 1
  ifconfig -a || return 1
  stty -a </dev/console
}

# ps has a different PID on each invocation but the same parent. NetBSD
# randomizes PIDs, so the order can change. Run sort after ps exits.
list_parents() {
  parents=$(exec ps -ax -o ppid=) || return 1
  if [ "${os}" = netbsd ]; then
    parents=$(printf '%s\n' "${parents}" | sort) || return 1
  fi
}

clean() {
  # DragonFly has an extra kernel thread while the CD is mounted.
  umount /mnt || return 1
  list_parents || return 1
  [ "${parents}" = "${processes}" ] || return 1
  [ "$(settings "$@")" = "${initial}" ] || return 1
  # FreeBSD creates three empty subdirectories in /var.
  for dir in "$@"; do
    for file in "${dir}"/* "${dir}"/.[!.]* "${dir}"/..?*; do
      case "${file}" in
        /var/log | /var/run | /var/tmp) continue ;;
      esac
      if [ -e "${file}" ] || [ -L "${file}" ]; then
        return 1
      fi
    done
  done
}

mount_payload() {
  if [ "${os}" = netbsd ]; then
    mount -t ffs -r "${payload}" /mnt
  else
    mount_cd9660 "${payload}" /mnt
  fi
}

processes=''
report ready
while :; do
  while :; do
    request=$(dd if="${status}" bs=512 count=1 2>/dev/null | tr -d '\000')
    case "${request}" in
      run | run.*) break ;;
    esac
    sleep 0.01
  done
  if [ "${request}" != run ] && [ -z "${processes}" ]; then
    if [ "${os}" = netbsd ]; then
      # init populated /dev on a writable tmpfs over the read-only root.
      mount -u -r -o union -t tmpfs tmpfs /dev || reboot -nq
    fi
    list_parents || reboot -nq
    processes=${parents}
    initial=$(settings "$@") || reboot -nq
  fi
  result=error
  if mount_payload; then
    if [ "${request}" = run ] || { IFS= read -r id </mnt/id && [ "${id}" = "${request}" ]; }; then
      /bin/sh /mnt/run.sh
      result=$?
      if [ -x /bin/drain-console ]; then
        /bin/drain-console || result=error
      fi
    fi
  fi
  if [ "${request}" = run ]; then
    report "${result}"
    exec sleep 600
  fi

  # Keep cleanup diagnostics (e.g., a busy /mnt) out of test output.
  if [ "${result}" != 0 ] || ! clean "$@" 2>/dev/null; then
    report "exit ${request} ${result}"
    exec sleep 600
  fi
  report "done ${request} 0"
done
