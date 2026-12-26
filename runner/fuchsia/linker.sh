#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

case "${0##*/}" in
  aarch64-*) arch=arm64 ;;
  x86_64-*) arch=x64 ;;
esac
arch_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../sdk/arch/${arch}" && pwd)
# rustc puts rust-lld on PATH and passes Scrt1.o by name. Resolve only
# inputs, including those in response files. Leave output names alone.
# Unlike prebuilt std, -Zbuild-std can omit the link to libunwind.a
# provided by rustup. Let the linker pull in any needed objects.
exec rust-lld "$@" "--remap-inputs=Scrt1.o=${arch_dir}/sysroot/lib/Scrt1.o" \
  -L"${arch_dir}/lib" -L"${arch_dir}/sysroot/lib" -lunwind
