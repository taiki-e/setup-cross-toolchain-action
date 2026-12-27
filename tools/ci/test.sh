#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck disable=SC2086
set -CeEuo pipefail
IFS=$'\n\t'
trap -- 's=$?; printf >&2 "%s\n" "${0##*/}:${LINENO}: \`${BASH_COMMAND}\` exit with ${s}"; exit ${s}' ERR
CDPATH='' cd -P -- "$(dirname -- "$0")"/../..

bail() {
  printf >&2 'error: %s\n' "$*"
  exit 1
}

set -x

# We cannot use uname -m here because uname -m on windows-11-arm returns "x86_64".
host=$(rustc -vV | grep -E '^host:' | cut -d' ' -f2)
target="$1"
if [[ "${target}" == "host-tuple" ]]; then
  target="${host}"
fi
target="${target%@*}"
target_lower="${target//-/_}"
target_lower="${target_lower//./_}"
target_upper=$(LC_ALL=C tr '[:lower:]' '[:upper:]' <<<"${target_lower}")
wd="$2"
base_rustflags="${RUSTFLAGS:-}"
exe=''
case "${target}" in
  *-windows*) exe='.exe' ;;
  wasm*) exe='.wasm' ;;
esac
# TODO: Print glibc version
uname -m
case "${target}" in
  *-android* | *-freebsd* | *-openbsd* | *-dragonfly*)
    cc="CC_${target_lower}"
    ar="AR_${target_lower}"
    bindgen_args="BINDGEN_EXTRA_CLANG_ARGS_${target_lower}"
    cc_target=$("${!cc}" -dumpmachine)
    bindgen_target=$(xargs "${!ar%/*}/clang" -dumpmachine <<<"${!bindgen_args}")
    [[ "${bindgen_target}" == "${cc_target}" ]] || bail "bindgen targets ${bindgen_target}, expected ${cc_target}"
    ;;
esac
case "${target}" in
  *-freebsd*) freebsd-version ;;
  *-illumos)
    # Check the ABI and declarations bindgen sees in strict C mode.
    bindgen_args="BINDGEN_EXTRA_CLANG_ARGS_${target_lower}"
    clang=clang
    if [[ "${target}" == aarch64-* ]]; then
      clang="${!ar%/*}/clang"
    fi
    if type -P "${clang}" >/dev/null; then
      xargs -a <(printf '%s\n' "${!bindgen_args}") "${clang}" -std=c11 -fsyntax-only -x c - <<'EOF'
#include <time.h>
#include <ucontext.h>
#include <wchar.h>
_Static_assert((__WCHAR_TYPE__)-1 < 0, "expected signed wchar_t");
int probe(struct timespec *t) { return clock_gettime(CLOCK_MONOTONIC, t); }
EOF
    fi
    ;;
esac
case "${target}" in
  # LLVM 23's MipsAsmPrinter traps on f64 to i64 casts at opt-level 0.
  mipsisa32r6*) export CARGO_PROFILE_DEV_OPT_LEVEL=1 ;;
esac

# Binding alone can succeed even if the guest's loopback interface is down.
loopback_test() {
  cat <<'EOF_RS'
#[test]
fn loopback() {
    use std::net::{Ipv4Addr, TcpListener, TcpStream, UdpSocket};
    let addr = (Ipv4Addr::LOCALHOST, 0);
    let listener = TcpListener::bind(addr).unwrap();
    let _client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
    listener.accept().unwrap();
    let socket = UdpSocket::bind(addr).unwrap();
    socket.send_to(b"ok", socket.local_addr().unwrap()).unwrap();
    socket.set_read_timeout(Some(std::time::Duration::from_secs(5))).unwrap();
    let mut buf = [0; 2];
    assert_eq!(socket.recv(&mut buf).unwrap(), 2);
    assert_eq!(&buf, b"ok");
}
EOF_RS
}

# The Fuchsia SDK provides a Rust sysroot but no C++ toolchain.
case "${target}" in
  *-fuchsia)
    tmp=$(mktemp -d)
    cargo new --edition 2021 --bin --vcs none "${tmp}/fuchsia-test"
    CDPATH='' cd -P -- "${tmp}/fuchsia-test"
    cat >|src/main.rs <<'EOF_RS'
// Link libc before libfdio, as can happen in standalone doctests.
// The file write below must still use libfdio.
#[link(name = "c")]
extern "C" {}

fn main() {
    assert!(std::env::args().skip(1).eq(["a b", "c'd", ""]));
    assert_eq!(std::env::var("RUST_TEST_THREADS").unwrap(), "1");
    std::fs::write("/tmp/test", b"ok").unwrap();
}

#[test]
fn unselected() {
    panic!();
}
EOF_RS
    loopback_test >>src/main.rs
    if [[ "${TEST_RUNNER:-}" == qemu-system ]]; then
      # Run different packages on the same guest by default.
      cargo run --target "${target}" -- 'a b' "c'd" ''
      runner_path=$(type -P "${target}-qemu-system-runner")
      instance_file="${runner_path%/*}/../instance"
      instance=''
      if [[ "${FUCHSIA_REUSE_EMULATOR:-}" == 1 || (-z "${FUCHSIA_REUSE_EMULATOR:-}" && "${RUNNER_ENVIRONMENT:-}" == github-hosted) ]]; then
        instance=$(readlink -- "${instance_file}")
      fi
      # A fresh emulator must not conflict with the shared package server
      # or stop it during cleanup, even when its test fails.
      check_failure() {
        if cargo test --target "${target}" -- --exact unselected >|failure.log 2>&1; then
          bail "Fuchsia runner ignored a test failure"
        fi
        cat -- failure.log
        grep -Fx 'error: Fuchsia guest reported failure' failure.log
      }
      if [[ -n "${instance}" && "${target}" == x86_64-* ]]; then
        FUCHSIA_REUSE_EMULATOR=0 check_failure
      fi
      cargo test --target "${target}" -- --exact loopback
      if [[ -n "${instance}" ]]; then
        [[ "$(readlink -- "${instance_file}")" == "${instance}" ]] || bail 'Fuchsia emulator was not reused'
      fi
      if [[ "${target}" == x86_64-* ]]; then
        check_failure
        if [[ -n "${instance}" ]]; then
          [[ ! -L "${instance_file}" && ! -L "${runner_path%/*}/../active" ]] || bail 'Fuchsia runner kept a failed guest'
        fi
      fi
    else
      cargo build --target "${target}"
      cargo test --target "${target}" --no-run
    fi
    exit 0
    ;;
esac

skip_run() {
  local runner_var="CARGO_TARGET_${target_upper}_RUNNER"
  case "${target}" in
    *-freebsd* | *-netbsd* | *-openbsd* | *-dragonfly* | *-illumos*)
      [[ "${TEST_RUNNER:-}" == qemu-system ]] || return 0
      [[ "${!runner_var:-}" == "${target}-qemu-system-runner" ]] || bail "runner for ${target} is not set"
      return 1
      ;;
    x86_64h-apple-darwin)
      case "${host}" in
        aarch64* | arm64*) return 0 ;;
      esac
      ;;
    aarch64*-darwin* | arm64*-darwin* | aarch64*-windows-msvc | arm64*-windows-msvc)
      case "${host}" in
        aarch64* | arm64*) ;;
        *) return 0 ;;
      esac
      ;;
  esac
  case "${host}" in
    aarch64* | arm64*)
      case "${target}" in
        aarch64* | arm64* | arm*hf | thumb*hf | *-darwin* | *-windows*) return 1 ;;
        arm* | thumb*)
          if [[ -f /etc/os-release ]] && grep -Eq '^ID=debian$' /etc/os-release; then
            return 1
          fi
          ;;
      esac
      ;;
    *)
      case "${target}" in
        x86_64-unknown-linux-gnux32) ;; # Cargo runner is required.
        i?86-* | x86_64*) return 1 ;;
      esac
      ;;
  esac
  if [[ -z "${!runner_var:-}" ]]; then
    bail "runner for ${target} is not set"
  fi
  return 1
}
cargo_run() {
  if skip_run; then
    cargo ${BUILD_STD:-} build -v --target "${target}" ${cargo_options[@]+"${cargo_options[@]}"} "$@"
  else
    cargo ${BUILD_STD:-} run -v --target "${target}" ${cargo_options[@]+"${cargo_options[@]}"} "$@"
  fi
}
cargo_test() {
  if skip_run; then
    cargo ${BUILD_STD:-} test --no-run -v --target "${target}" ${DOCTEST_XCOMPILE:-} ${cargo_options[@]+"${cargo_options[@]}"} "$@"
  else
    cargo ${BUILD_STD:-} test -v --target "${target}" ${DOCTEST_XCOMPILE:-} ${cargo_options[@]+"${cargo_options[@]}"} "$@"
  fi
}
run_native() {
  case "${target}" in
    x86_64-unknown-linux-gnux32 | *-freebsd* | *-netbsd* | *-openbsd* | *-dragonfly* | *-illumos*) return ;; # Cargo runner is required.
    # .wasm file is not executable.
    wasm32-wasip[2-3]) return ;;
  esac
  if skip_run; then
    return
  fi
  "${target_dir}/${target}/${profile}/rust-test${exe}"
}
run_tests() {
  case "${target}" in
    # TODO(sparc): stack overflow
    sparc-*-linux-*) ;;
    *)
      profile=debug
      cargo_run
      cargo_test
      run_native
      ls -- "${target_dir}/${target}/${profile}"
      cp -- "${target_dir}/${target}/${profile}/rust-test${exe}" "/tmp/artifacts/rust-test1-${profile}${exe}"
      ;;
  esac

  profile=release
  cargo_run --release
  cargo_test --release
  run_native
  ls -- "${target_dir}/${target}/${profile}"
  cp -- "${target_dir}/${target}/${profile}/rust-test${exe}" "/tmp/artifacts/rust-test${test_id}-${profile}${exe}"
  _=$((test_id++))
  cargo clean
}

CDPATH='' cd -P -- "${wd}"
mkdir -p -- /tmp/artifacts/
target_dir=$(cargo metadata --format-version=1 --no-deps | jq -r '.target_directory')
test_id=1

case "${target}" in
  x86_64-unknown-linux-gnux32 | x86_64-unknown-dragonfly | x86_64-unknown-illumos)
    if ! skip_run; then
      mkdir -p -- tests
      loopback_test >|tests/loopback.rs
    fi
    ;;
esac

cargo_options=()
case "${target}" in
  # Disable C++ build for:
  # - musl with static linking
  # - WASI
  *-linux-musl* | *-wasi*) cargo_options+=(--no-default-features) ;;
esac
case "${target}" in
  csky-*)
    # The QEMU workaround for PIE executables must not override -shared.
    "${target}-gcc" -fPIC -shared hello_c.c -o hello_c.so
    "${target}-g++" -fPIC -shared hello_cpp.cpp -o hello_cpp.so
    ;;
  *-freebsd*)
    if [[ "${TEST_RUNNER:-}" == qemu-system ]]; then
      # The minimal guest needs both locale data and conversion modules.
      "${!cc}" -x c - -o test-locale <<'EOF'
#include <iconv.h>
#include <locale.h>

int main(void) {
    return !setlocale(LC_ALL, "C.UTF-8") || iconv_open("UTF-16LE", "UTF-8") == (iconv_t)-1;
}
EOF
      "${target}-qemu-system-runner" ./test-locale
    fi
    ;;
  *-dragonfly)
    # The Rust linker workaround must not add dependencies to C objects.
    "${!cc}" -nostdlib -shared -x c /dev/null -o empty.so
    dynamic=$("${READELF}" -d empty.so)
    [[ "${dynamic}" != *'(NEEDED)'* ]] || bail "unexpected dependency in empty.so"
    ;;
  # With static linking (default for target other than mips{,el}-unknown-linux-musl/mips64-openwrt-linux-musl)
  *-linux-musl*) export RUSTFLAGS="${base_rustflags} -C target-feature=+crt-static -C link-self-contained=yes" ;;
esac
run_tests

check_vm_reuse() {
  local runner_path guest tmp output pid status reuse
  runner_path=$(type -P "${target}-qemu-system-runner")
  guest="${runner_path%/*}/../guest"
  if [[ "${target}" == *-illumos ]]; then
    reuse="${ILLUMOS_REUSE_VM:-1}"
  else
    reuse="${BSD_REUSE_VM:-1}"
  fi
  if [[ -f "${runner_path%/*}/../kvm" || -f "${runner_path%/*}/../fresh" || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
    [[ ! -e "${guest}" ]] || bail 'unexpected VM reuse'
    return
  fi
  # Opting out for this step leaves any earlier guest paused.
  [[ "${reuse}" == 1 ]] || return 0
  # Check that the same guest runs different payloads and preserves exit codes.
  tmp=$(mktemp -d)
  cat >"${tmp}/test" <<'EOF'
#!/bin/sh
printf '%s' "$1"
if [ "$2" = x86_64-unknown-illumos ]; then
  : >.leftover
fi
EOF
  cat >"${tmp}/test2" <<'EOF'
#!/bin/sh
if [ -e .leftover ]; then exit 1; fi
case "$1" in
  x86_64-unknown-illumos) : >/etc/svc/volatile/.leftover ;;
  device) chmod 000 /dev/poll ;;
  ipv6) ifconfig lo0 inet6 plumb && ifconfig lo0 inet6 up ;;
  fresh)
    : >/var/tmp/fresh || exit 1
    kill -INT -- "$$"
    ;;
  failure)
    case "$2" in
      i686-unknown-freebsd | x86_64-unknown-freebsd) dd if=/dev/zero bs=1024 count=41 2>/dev/null || exit 1 ;;
    esac
    printf 'done'
    exit 37
    ;;
  aarch64-unknown-freebsd) ifconfig lo0 down ;;
  aarch64-unknown-netbsd) ifconfig lo1 create ;;
  aarch64-unknown-openbsd) stty -f /dev/console -onlcr ;;
  powerpc64le-unknown-freebsd) chflags uchg /tmp ;;
  powerpc64-unknown-freebsd) mount -t tmpfs -u -o noexec tmpfs /tmp ;;
  x86_64-unknown-dragonfly) chmod 640 /dev/tty ;;
  *-unknown-*) : >.leftover ;;
  *) exit "$1" ;;
esac
EOF
  # Cargo may have left a paused guest. Retire it before testing startup.
  status=0
  "${runner_path}" "${tmp}/test2" failure "${target}" >"${tmp}/output" || status=$?
  [[ "${status}" == 37 ]] || bail "expected exit status 37, got ${status}"
  # A failing guest can still have data queued on the serial console.
  [[ "$(tail -c 4 "${tmp}/output")" == 'done' ]] || bail 'truncated VM output'
  [[ ! -e "${guest}" ]] || bail 'runner kept a failed guest'
  # Inherited shell options must not change the VM PID or leak the lock.
  output=$(env SHELLOPTS=monitor:noglob TMOUT=1 "${runner_path}" "${tmp}/test" 'a b' "${target}")
  flock -w 2 "${runner_path%/*}/../lock" true || bail 'VM kept the runner lock'
  [[ "${output}" == 'a b' ]] || bail "unexpected VM runner output '${output}'"
  pid=$(<"${guest}.pid")
  "${runner_path}" "${tmp}/test2" 0
  [[ "$(<"${guest}.pid")" == "${pid}" ]] || bail 'VM was not reused'
  if [[ "${target}" == aarch64-unknown-netbsd ]]; then
    # Opting out must not retire a paused guest, even on failure.
    status=0
    BSD_REUSE_VM=0 "${runner_path}" "${tmp}/test2" 37 || status=$?
    [[ "${status}" == 37 && "$(<"${guest}.pid")" == "${pid}" ]] || bail 'BSD runner did not honor BSD_REUSE_VM=0'
  elif [[ "${target}" == x86_64-unknown-illumos ]]; then
    # SIGINT must terminate the test without interrupting the guest shell.
    status=0
    ILLUMOS_REUSE_VM=0 "${runner_path}" "${tmp}/test2" fresh || status=$?
    [[ "${status}" == 130 ]] || bail "expected exit status 130, got ${status}"
    [[ "$(<"${guest}.pid")" == "${pid}" ]] || bail 'illumos runner retired the shared guest'
  fi
  "${runner_path}" "${tmp}/test2" "${target}"
  [[ ! -e "${guest}" ]] || bail 'runner kept a dirty guest'
  if [[ "${target}" == x86_64-unknown-illumos ]]; then
    "${runner_path}" "${tmp}/test2" device
    [[ ! -e "${guest}" ]] || bail 'illumos runner kept a guest with changed device permissions'
    "${runner_path}" "${tmp}/test2" ipv6
    [[ ! -e "${guest}" ]] || bail 'illumos runner kept a guest with IPv6 enabled'
  fi
  rm -rf -- "${tmp:?}"
}
case "${target}" in
  x86_64-unknown-linux-gnux32)
    if [[ "${CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNUX32_RUNNER:-}" == "${target}-qemu-system-runner" ]]; then
      # Exercise both the no-argument fast path and an empty first argument.
      tmp=$(mktemp -d)
      cat >"${tmp}/test" <<'EOF'
#!/bin/busybox sh
printf '%s\n' "$#" "$@"
exit 37
EOF
      status=0
      output=$("${target}-qemu-system-runner" "${tmp}/test") || status=$?
      [[ "${status}" == 37 && "${output}" == 0 ]] || bail "unexpected x32 result '${output}' (${status})"
      # Bash accepts 04 for fd 4. The trace should survive opening the cleanup pipe.
      status=0
      output=$(timeout -k 5s 1m env SHELLOPTS=xtrace BASH_XTRACEFD=04 "${target}-qemu-system-runner" "${tmp}/test" '' 'a b' 4>"${tmp}/trace") || status=$?
      [[ "${status}" == 37 && "${output}" == $'2\n\na b' ]] || bail "unexpected x32 arguments or exit status (${status})"
      grep -Fq 'exit 37' "${tmp}/trace" || bail 'x32 runner lost the trace descriptor'
      rm -rf -- "${tmp:?}"
    fi
    ;;
  *-freebsd | *-netbsd | *-openbsd | *-dragonfly | *-illumos)
    if [[ "${TEST_RUNNER:-}" == qemu-system ]]; then
      check_vm_reuse
    fi
    ;;
esac

cargo_options=()
case "${target}" in
  *-linux-musl*)
    # With dynamic linking (default for mips{,el}-unknown-linux-musl/mips64-openwrt-linux-musl)
    case "${host}" in
      aarch64* | arm64*)
        case "${target}" in
          # TODO: No such file or directory
          armv7*hf | thumbv7*hf | aarch64-*) ;;
          *)
            export RUSTFLAGS="${base_rustflags} -C target-feature=-crt-static"
            run_tests
            ;;
        esac
        ;;
      *)
        case "${target}" in
          # TODO: No such file or directory
          i?86-* | x86_64*) ;;
          *)
            export RUSTFLAGS="${base_rustflags} -C target-feature=-crt-static"
            run_tests
            ;;
        esac
        ;;
    esac
    ;;
esac
