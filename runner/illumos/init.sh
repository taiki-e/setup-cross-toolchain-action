#!/bin/sh
# SPDX-License-Identifier: Apache-2.0 OR MIT
export PATH=/bin:/usr/bin:/sbin:/usr/sbin
exec >/dev/console 2>&1 </dev/null

writable_root() {
  mount -o remount / || uadmin 1 1
  devfsadm || uadmin 1 1
}
# Configure private guests once, before saving the VM.
if [ -f fresh ]; then
  writable_root
fi
case "$(uname -p)" in
  i386)
    status=/devices/pci@0,0/pci1af4,2@2/blkdev@0,0:q,raw
    payload=/devices/pci@0,0/pci1af4,2@3/blkdev@0,0:q,raw
    hostname localhost
    ifconfig lo0 plumb
    ifconfig lo0 up
    export LD_LIBRARY_PATH_64=/tmp
    ;;
esac
# Preserve tabs and newlines from the test on the serial console.
stty -opost </dev/console

report() {
  printf '%s\n' "$1" | dd of="${status}" bs=512 count=1 conv=sync 2>/dev/null || uadmin 1 1
}

settings() {
  ps -e -o ppid= || return 1
  # A test can leave mounts behind or write to the installer's
  # separate tmpfs even while the root filesystem is read-only.
  cat -- /etc/mnttab || return 1
  # Include high-resolution change times to catch same-size writes.
  LC_ALL=C ls -ain -cE -- /etc/svc/volatile || return 1
  # Device permissions can outlive a test. Ignore access and modification times.
  # shellcheck disable=SC2012 # Fixed paths. The installer lacks stat.
  LC_ALL=C ls -Lin -- /dev/console /dev/null /dev/zero /dev/random /dev/urandom /dev/tty /dev/poll \
    | awk '{ print $1, $2, $4, $5 } END { exit NR != 7 }' || return 1
  hostname || return 1
  ifconfig -a || return 1
  stty -a </dev/console
}

clean() {
  CDPATH='' cd -P -- / || return 1
  umount /tmp || return 1
  current=$(settings) || return 1
  [ "${current}" = "${initial}" ]
}

# By default ksh exits if the foreground command dies from SIGINT.
# Catch it here so we can report the test's status to the host.
trap -- : INT

initial=''
report ready
while :; do
  while :; do
    request=$(dd if="${status}" bs=512 count=1 2>/dev/null | tr -d '\000')
    case "${request}" in
      run | run.*) break ;;
    esac
    sleep 0.01
  done
  if [ "${request}" = run ]; then
    # Also provide a writable root when an invocation opts out of reuse.
    [ -f fresh ] || writable_root
  else
    if [ -z "${initial}" ]; then
      # Keep the root and runtime libraries read-only. Cover the original
      # /tmp with a new tmpfs for each executable.
      CDPATH='' cd -P -- / || uadmin 1 1
      mount -F lofs -o ro /tmp /mnt || uadmin 1 1
      export LD_LIBRARY_PATH_64=/mnt
      initial=$(settings) || uadmin 1 1
    fi
    mount -O -F tmpfs swap /tmp || uadmin 1 1
    CDPATH='' cd -P -- /tmp || uadmin 1 1
  fi

  result=error
  if cpio -iC 65536 -H ustar <"${payload}" 2>/dev/null; then
    if [ "${request}" = run ] || { IFS= read -r id </tmp/id && [ "${id}" = "${request}" ]; }; then
      /bin/sh run.sh
      result=$?
      # On illumos /bin/sh is ksh93, which reports 256 + signal.
      if [ "${result}" -gt 255 ]; then
        result=$((result - 128))
      fi
    fi
  fi
  if [ "${request}" = run ]; then
    report "${result}"
    exec sleep 600
  fi
  if [ "${result}" != 0 ] || ! clean 2>/dev/null; then
    report "exit ${request} ${result}"
    exec sleep 600
  fi
  report "done ${request} 0"
done
