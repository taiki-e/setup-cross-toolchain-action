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
esac
case "${target}" in
  # LLVM 23's MipsAsmPrinter traps on f64 to i64 casts at opt-level 0.
  mipsisa32r6*) export CARGO_PROFILE_DEV_OPT_LEVEL=1 ;;
esac

skip_run() {
  local runner_var="CARGO_TARGET_${target_upper}_RUNNER"
  case "${target}" in
    *-freebsd* | *-netbsd* | *-openbsd* | *-dragonfly*)
      [[ "${TEST_RUNNER:-}" == qemu-system ]] || return 0
      [[ "${!runner_var:-}" == "${target}-qemu-system-runner" ]] || bail "runner for ${target} is not set"
      return 1
      ;;
    *-illumos*) return 0 ;;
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
    x86_64-unknown-linux-gnux32 | *-freebsd* | *-netbsd* | *-openbsd* | *-dragonfly*) return ;; # Cargo runner is required.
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
