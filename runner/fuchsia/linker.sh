#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

target="${0##*/}"
target="${target%-linker}"
case "${target}" in
  aarch64-*) arch=arm64 ;;
  x86_64-*) arch=x64 ;;
esac
arch_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../sdk/arch/${arch}" && pwd)
# cargo-careful replaces the sysroot with one that lacks libunwind.a.
target_libdir=$(rustc --print target-libdir --target "${target}")
# rustc puts rust-lld on PATH and passes Scrt1.o by name. Resolve only
# inputs, including those in response files. Leave output names alone.
# Unlike prebuilt std, -Zbuild-std can omit the link to libunwind.a
# provided by rustup. Let the linker pull in any needed objects.
# If -lc precedes -lfdio, libc's weak I/O stubs can satisfy all references.
# Keep libfdio even then, or calls such as pipe() will trap at runtime.
exec rust-lld "$@" "--remap-inputs=Scrt1.o=${arch_dir}/sysroot/lib/Scrt1.o" \
  -L"${arch_dir}/lib" -L"${arch_dir}/sysroot/lib" -L"${target_libdir}" -lunwind --no-as-needed -lfdio
