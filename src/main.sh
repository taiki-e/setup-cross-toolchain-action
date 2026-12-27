#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -CeEuo pipefail
IFS=$'\n\t'

x() {
  (
    set -x
    "$@"
  )
}
g() {
  IFS=' '
  local cmd="$*"
  IFS=$'\n\t'
  printf '::group::%s\n' "${cmd#retry }"
  "$@"
  printf '::endgroup::\n'
}
retry() {
  for i in {1..10}; do
    if "$@"; then
      return 0
    else
      sleep "${i}"
    fi
  done
  "$@"
}
bail() {
  printf '::error::%s\n' "$*"
  exit 1
}
warn() {
  printf '::warning::%s\n' "$*"
}
normalize_comma_or_space_separated() {
  # Normalize whitespace characters into space because it's hard to handle single input contains lines with POSIX sed alone.
  local list="${1//[$'\r\n\t']/ }"
  if [[ "${list}" == *","* ]]; then
    # If a comma is contained, consider it is a comma-separated list.
    # Drop leading and trailing whitespaces in each element.
    sed -E 's/ *, */,/g; s/^.//; s/,,$/,/' <<<",${list},"
  else
    # Otherwise, consider it is a whitespace-separated list.
    # Convert whitespace characters into comma.
    sed -E 's/ +/,/g; s/^.//' <<<" ${list} "
  fi
}
if ! type -P sudo >/dev/null; then
  sudo() { "$@"; }
fi

export DEBIAN_FRONTEND=noninteractive
export CARGO_NET_RETRY=10
export RUSTUP_MAX_RETRIES=10

# As a general rule, we use the latest stable version or one previous stable
# version as the default runner version.
# NB: Sync with readme.
# https://github.com/taiki-e/qemu/releases
default_qemu_version='11.2'
# https://github.com/taiki-e/dockerfiles/pkgs/container/valgrind
default_valgrind_version='3.28.1'
# https://dl.winehq.org/wine-builds/ubuntu/pool/main/w/wine/
default_wine_version='10.0.0.0'

if [[ $# -gt 0 ]]; then
  bail "invalid argument '$1'"
fi
if ! type -P rustup >/dev/null || ! type -P cargo >/dev/null || ! type -P rustc >/dev/null; then
  bail 'setup-cross-toolchain-action requires rustup, cargo, and rustc'
fi

target="${INPUT_TARGET:?}"
runner="${INPUT_RUNNER:-}"
package="${INPUT_PACKAGE:-}"
packages=()
if [[ -n "${package}" ]]; then
  while IFS= read -rd,; do
    packages+=("${REPLY}")
  done < <(normalize_comma_or_space_separated "${package}")
fi

rustc_verbose_version=$(rustc -vV)
host=$(grep -E '^host:' <<<"${rustc_verbose_version}" | cut -d' ' -f2)
if [[ "${target}" == "host-tuple" ]]; then
  target="${host}"
fi
rustc_version=$(grep -E '^release:' <<<"${rustc_verbose_version}" | cut -d' ' -f2)
rustc_minor_version="${rustc_version#*.}"
rustc_minor_version="${rustc_minor_version%%.*}"
printf 'rustc version: %s\n' "${rustc_version}"
printf 'host: %s\n' "${host}"
printf 'target: %s\n' "${target}"
[[ "${rustc_minor_version}" =~ ^[0-9]+$ ]] || bail "invalid rust version format from rustc -vV"

api_level=''
sys_version=''
if [[ "${target}" == *"@"* ]]; then
  case "${target}" in
    *-android*)
      api_level="${target#*@}"
      [[ "${api_level}" =~ ^[0-9]+$ ]] || bail "invalid Android API level '${api_level}'"
      ;;
    *-freebsd* | *-netbsd*)
      sys_version="${target#*@}"
      [[ "${sys_version}" =~ ^[0-9]+$ ]] || bail "invalid BSD version '${sys_version}'"
      ;;
    *) bail "versioned target triple ('${target}') is currently only supported on BSDs and Android" ;;
  esac
  target="${target%@*}"
fi
target_lower="${target//-/_}"
target_lower="${target_lower//./_}"
target_upper=$(LC_ALL=C tr '[:lower:]' '[:upper:]' <<<"${target_lower}")
rustup_targets=$(RUSTUP_TERM_COLOR=never rustup target list)
runner_tmp=$(mktemp -d "${RUNNER_TEMP:?}/setup-cross-toolchain-action.XXXXXXXXXX")
tmp="${runner_tmp}/tmp"
cleanup() {
  if [[ $? -ne 0 ]]; then
    rm -rf -- "${runner_tmp:?}"
  else
    rm -rf -- "${tmp:?}"
    rmdir -- "${runner_tmp}" 2>/dev/null || true
  fi
}
trap -- cleanup EXIT
mkdir -- "${tmp}"

build_std=''
if ! grep -Fxq -e "${target}" -e "${target} (installed)" <<<"${rustup_targets}"; then
  rustc --target "${target}" --print sysroot >/dev/null
  build_std=1
fi

download_and_checksum() {
  local checksum="${1:?}"
  shift
  retry curl --proto '=https' --tlsv1.2 -fsSL --retry 10 "$@"
  sha256sum -c "${GITHUB_ACTION_PATH}/hashes/${checksum}.sha256" >/dev/null
}
# Drain every worker before the EXIT trap can remove its working directory.
# Bare wait loses failures, including checksum mismatches.
wait_for_downloads() {
  local pid ret=0
  for pid in "$@"; do
    wait "${pid}" || ret=$?
  done
  return "${ret}"
}
download_bsd_sets() {
  local prefix="$1" url="$2" file downloads=()
  shift 2
  for file in "$@"; do
    download_and_checksum "${prefix}-${file##*/}" -o "${file##*/}" "${url}/${file}" &
    downloads+=("$!")
  done
  wait_for_downloads "${downloads[@]}"
}
install_apt_packages() {
  if [[ ${#apt_packages[@]} -gt 0 ]]; then
    if [[ -n "${dpkg_add_architecture}" ]]; then
      sudo dpkg --add-architecture "${dpkg_add_architecture}"
      case "${dpkg_add_architecture}" in
        amd64 | i386) ;;
        *)
          # Workaround for "Failed to fetch https://security.ubuntu.com/ubuntu/dists/*/main/binary-*/Packages" error
          local ports=$'https://ports.ubuntu.com/ubuntu-ports/\tpriority:10'
          if [[ -f /etc/apt/apt-mirrors.txt ]] && grep -Fxq 'ID=ubuntu' /etc/os-release \
            && ! grep -Fxq "${ports}" /etc/apt/apt-mirrors.txt; then
            printf '\n%s\n' "${ports}" | sudo tee -a -- /etc/apt/apt-mirrors.txt
          fi
          ;;
      esac
      dpkg_add_architecture=''
    fi
    retry sudo apt-get -o Acquire::Retries=10 -qq update
    if ! retry sudo apt-get -o Acquire::Retries=10 -o Dpkg::Use-Pty=0 install -y --no-install-recommends "${apt_packages[@]}"; then
      # Workaround for https://github.com/taiki-e/setup-cross-toolchain-action/issues/15
      sudo apt-get -o Acquire::Retries=10 -o Dpkg::Use-Pty=0 upgrade -y
      sudo apt-get -o Acquire::Retries=10 -o Dpkg::Use-Pty=0 install -y --no-install-recommends "${apt_packages[@]}"
    fi
    apt_packages=()
  fi
}
# Runner dependencies are unversioned host tools. Avoid updating APT and
# upgrading unrelated packages when the runner image already provides them.
add_runner_packages() {
  local pkg arch
  arch=$(dpkg --print-architecture)
  for pkg in "$@"; do
    case "$(dpkg-query -W -f='${db:Status-Eflag} ${db:Status-Status} ${Architecture}' "${pkg}" 2>/dev/null)" in
      "ok installed ${arch}" | 'ok installed all') ;;
      *) apt_packages+=("${pkg}") ;;
    esac
  done
}
install_llvm() {
  # https://github.com/taiki-e/dockerfiles/blob/998a9ad25ae76314d9439681de4d5fe70bb25430/build-base/apt.Dockerfile#L68
  printf '::group::Install LLVM\n'
  if ! type -P curl >/dev/null; then
    apt_packages+=(ca-certificates curl)
  fi
  if ! type -P gpg >/dev/null; then
    apt_packages+=(gnupg)
  fi
  install_apt_packages
  codename=$(grep -E '^VERSION_CODENAME=' /etc/os-release | cut -d= -f2)
  # FreeBSD 13.5 ships libc++ 19. FreeBSD 14.5's libc++ requires Clang 19 or newer.
  case "${codename}:${sys_version}" in
    *:8.0) llvm_version=21 ;;      # OpenBSD 8.0 libc++ requires Clang 20+.
    resolute:*) llvm_version=21 ;; # ubuntu 26.04
    trixie:*) llvm_version=19 ;;   # debian 13
    bionic:12) llvm_version=13 ;;  # ubuntu 18.04
    noble:12) llvm_version=18 ;;   # ubuntu 24.04
    *:12) llvm_version=15 ;;
    *) llvm_version=19 ;;
  esac
  case "${codename}:${llvm_version}" in
    noble:18 | noble:19 | trixie:19 | resolute:21) ;;
    *)
      local suite="llvm-toolchain-${codename}-${llvm_version}"
      # On Ubuntu 18.04 arm64, only the snapshot archive has LLVM 19.
      if [[ "${suite}" == llvm-toolchain-bionic-19 && "${RUNNER_ARCH}" == ARM64 ]]; then
        suite=llvm-toolchain-bionic
      fi
      sudo mkdir -pm755 -- /etc/apt/keyrings
      retry curl --proto '=https' --tlsv1.2 -fsSL --retry 10 -o "${tmp}/llvm-snapshot.gpg.key" \
        https://apt.llvm.org/llvm-snapshot.gpg.key
      gpg --dearmor -o "${tmp}/llvm-snapshot.gpg" "${tmp}/llvm-snapshot.gpg.key"
      sudo install -m 0644 -- "${tmp}/llvm-snapshot.gpg" /etc/apt/keyrings/llvm-snapshot.gpg
      sudo tee -- "/etc/apt/sources.list.d/${suite}.list" >/dev/null \
        <<<"deb [signed-by=/etc/apt/keyrings/llvm-snapshot.gpg] https://apt.llvm.org/${codename}/ ${suite} main"
      ;;
  esac
  apt_packages+=(
    clang-"${llvm_version}"
    libclang-"${llvm_version}"-dev
    lld-"${llvm_version}"
    llvm-"${llvm_version}"
    llvm-"${llvm_version}"-dev
  )
  # Install the guest image tools in the same APT transaction as LLVM.
  if [[ "${runner}" == qemu-system ]]; then
    add_runner_packages ca-certificates curl tar zstd genisoimage diffutils util-linux
    case "${target}" in
      *-freebsd)
        add_runner_packages xz-utils
        if [[ "${target}" == aarch64-* ]]; then
          add_runner_packages mtools
        fi
        ;;
      *-openbsd) add_runner_packages gzip makefs ;;
      *-dragonfly) add_runner_packages lbzip2 libarchive-tools ;;
    esac
  fi
  install_apt_packages
  printf '::endgroup::\n'
}
set_gcc() {
  local prefix="$1"
  local suffix="${2:-}" linker="${3:-gcc}"
  cat >>"${GITHUB_ENV}" <<EOF
CARGO_TARGET_${target_upper}_LINKER=${prefix}${linker}${suffix}
CC_${target_lower}=${prefix}gcc${suffix}
CXX_${target_lower}=${prefix}g++${suffix}
EOF
}
set_clang() {
  local prefix="$1" linker="${2:-clang}"
  cat >>"${GITHUB_ENV}" <<EOF
CARGO_TARGET_${target_upper}_LINKER=${prefix}${linker}
CC_${target_lower}=${prefix}clang
CXX_${target_lower}=${prefix}clang++
EOF
}
set_gnu_binutils() {
  local prefix="$1"
  cat >>"${GITHUB_ENV}" <<EOF
AR_${target_lower}=${prefix}ar
RANLIB_${target_lower}=${prefix}ranlib
STRIP=${prefix}strip
OBJDUMP=${prefix}objdump
EOF
}
set_llvm_binutils() {
  local prefix="${1:-}llvm-"
  cat >>"${GITHUB_ENV}" <<EOF
AR_${target_lower}=${prefix}ar
RANLIB_${target_lower}=${prefix}ranlib
AR=${prefix}ar
NM=${prefix}nm
STRIP=${prefix}strip
OBJCOPY=${prefix}objcopy
OBJDUMP=${prefix}objdump
READELF=${prefix}readelf
EOF
}

# Prepare the wrappers and tool links before copying the toolchain to /usr/local.
prepare_bsd_llvm() {
  install_llvm
  local llvm_bin="/usr/lib/llvm-${llvm_version}/bin" prefix="${tmp}/toolchain/bin/${target}-" tool
  local llvm_tools=(ar ranlib nm strip objcopy objdump readelf addr2line)
  sed -Ei "1a export PATH=\"${llvm_bin}:\${PATH}\"" "${prefix}clang"{,++}
  # CMake looks for both target-ar and target-llvm-ar next to the compiler.
  for tool in "${llvm_tools[@]}"; do
    ln -s -- "${llvm_bin}/llvm-${tool}" "${prefix}${tool}"
    ln -s -- "${llvm_bin}/llvm-${tool}" "${prefix}llvm-${tool}"
  done
  ln -s -- "${llvm_bin}/ld.lld" "${prefix}ld"
  ln -s -- "${llvm_bin}/ld.lld" "${prefix}ld.lld"
  set_clang "${toolchain_dir}/bin/${target}-" "${1:-}"
  set_llvm_binutils "${llvm_bin}/"
}
prepare_dragonfly_llvm() {
  local sysroot="${tmp}/toolchain/${target}" lib dest
  # The release CD has absolute links such as libc.so -> /lib/libc.so.8.
  # Resolve them within the sysroot so LLD does not fall back to libc.a.
  for lib in "${sysroot}"/usr/lib/{,priv/}*.so; do
    if [[ -L "${lib}" ]]; then
      dest=$(readlink -- "${lib}")
      if [[ "${dest}" == /* ]]; then
        ln -sfnr -- "${sysroot}${dest}" "${lib}"
      fi
    fi
  done
  # Keep rustc's extra libraries out of ordinary C and C++ links.
  local linker="${tmp}/toolchain/bin/${target}-rust-clang"
  cat >"${linker}" <<'EOF'
#!/bin/sh
linker="${0%-rust-clang}-clang"
for arg in "$@"; do
  case "${arg}" in
    -nostdlib | -r) exec "${linker}" "$@" ;;
  esac
done
# rustc uses -nodefaultlibs, skipping Clang's libstdc++ search path.
# Keep libpthread even for doctests, or libc's stubs report no stack.
exec "${linker}" -Wl,-rpath,/usr/lib/gcc80 -Wl,--push-state,--no-as-needed,-lpthread,--pop-state "$@"
EOF
  chmod +x -- "${linker}"
  prepare_bsd_llvm rust-clang
}
prepare_illumos_gcc() {
  # rustc passes illumos ld options to GNU ld, which warns and ignores them.
  local linker="${tmp}/toolchain/bin/${target}-rust-gcc"
  cat >"${linker}" <<'EOF'
#!/usr/bin/env bash
set -eu
linker="${0%-rust-gcc}-gcc"
# When the command line is too long, rustc retries with one escaped
# argument per line. Leave quoting and path handling to GCC.
if [[ $# == 1 && $1 == @* ]]; then
  rsp=$(mktemp)
  trap -- 'rm -f -- "${rsp}"' EXIT
  LC_ALL=C sed -E -e 's/^-Wl,-z,ignore$/-Wl,--as-needed/' -e 's/^-Wl,-z,record$/-Wl,--no-as-needed/' -- "${1#@}" >|"${rsp}"
  "${linker}" "@${rsp}"
  exit
fi
args=()
for arg in "$@"; do
  case "${arg}" in
    -Wl,-z,ignore) args+=('-Wl,--as-needed') ;;
    -Wl,-z,record) args+=('-Wl,--no-as-needed') ;;
    *) args+=("${arg}") ;;
  esac
done
exec "${linker}" "${args[@]}"
EOF
  chmod +x -- "${linker}"
  set_gcc "${target}-" '' rust-gcc
  set_gnu_binutils "${target}-"
}
install_rust_cross_toolchain() {
  printf '::group::Install toolchain\n'
  rust_cross_toolchain_used=1
  toolchain_dir=/usr/local
  # TODO: distribute rust-cross-toolchain without docker
  install_docker
  # https://github.com/taiki-e/rust-cross-toolchain/pkgs/container/rust-cross-toolchain
  local arch
  case "${host_arch}" in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64v8 ;;
    *) bail "unsupported runner.arch '${RUNNER_ARCH}'" ;;
  esac
  retry docker create --name rust-cross-toolchain "ghcr.io/taiki-e/rust-cross-toolchain:${target}${sys_version}-dev-${arch}"
  docker cp -- "rust-cross-toolchain:/${target}" "${tmp}"/toolchain
  case "${target}" in
    aarch64-pc-windows-gnullvm)
      docker cp -- "rust-cross-toolchain:/opt/wine-arm64" "${tmp}"/wine-arm64
      sudo cp -R -- "${tmp}"/wine-arm64 /opt/wine-arm64
      ;;
  esac
  docker rm -f -- rust-cross-toolchain >/dev/null
  case "${target}" in
    *-freebsd*) prepare_bsd_llvm ;;
    *-dragonfly*) prepare_dragonfly_llvm ;;
    x86_64-unknown-illumos) prepare_illumos_gcc ;;
    *-openbsd*)
      # OpenBSD ships only versioned shared libraries. Without .so links,
      # Linux LLD picks libc.a even when building a dynamic executable.
      local lib
      for lib in "${tmp}/toolchain/${target}"/usr/lib/lib*.so.[0-9]*; do
        ln -s -- "${lib##*/}" "${lib%.so.*}.so"
      done
      prepare_bsd_llvm
      ;;
  esac
  case "${target}" in
    csky-*)
      toolchain_dir="${runner_tmp}/${target}"
      mv -- "${tmp}"/toolchain "${toolchain_dir}"
      rm -f -- "${toolchain_dir}"/bin/qemu-*
      export PATH="${toolchain_dir}/bin:${PATH}"
      printf '%s\n' "${toolchain_dir}/bin" >>"${GITHUB_PATH}"
      ;;
    *) sudo cp -R -- "${tmp}"/toolchain/. "${toolchain_dir}"/ ;;
  esac
  # https://github.com/taiki-e/rust-cross-toolchain/blob/a92f4cc85408460235b024933451f0350e08b726/docker/test/entrypoint.sh#L47
  case "${target}" in
    aarch64_be-unknown-linux-gnu | armeb-unknown-linux-gnueabi* | arm-unknown-linux-gnueabihf) sysroot_dir="/usr/local/${target}/libc" ;;
    csky-*)
      # Both images ship the same multilib compiler, which defaults to soft float.
      local multilib='' flags='' no_pie='' cc
      if [[ "${target}" == *hf ]]; then
        multilib=/ck860v/hard-fp
        flags=' -march=ck860v -mhard-float'
      fi
      sysroot_dir="${toolchain_dir}/${target}/libc${multilib}"
      if [[ -n "${use_qemu_user}" ]]; then
        # PIEs built with this SDK crash on startup under qemu-cskyv2.
        no_pie=-no-pie
        # Make the GCC runtime libraries visible under QEMU_LD_PREFIX.
        ln -s -- "${toolchain_dir}/${target}/lib${multilib}"/*.so.* "${sysroot_dir}/lib/"
      fi
      for cc in gcc g++; do
        rm -f -- "${toolchain_dir}/bin/${target}-${cc}"
        # With this SDK, a trailing -no-pie overrides -shared and pulls in crt1.o.
        cat >"${toolchain_dir}/bin/${target}-${cc}" <<EOF
#!/bin/sh
no_pie=${no_pie}
for arg in "\$@"; do
  if [ "\${arg}" = -shared ]; then
    no_pie=''
    break
  fi
done
exec csky-abiv2-linux-${cc} "\$@"${flags} \${no_pie:+"\${no_pie}"}
EOF
        chmod +x "${toolchain_dir}/bin/${target}-${cc}"
      done
      ;;
    riscv32gc-unknown-linux-gnu) sysroot_dir="${toolchain_dir}/sysroot" ;;
    loongarch64-unknown-linux-gnu)
      sysroot_dir="${toolchain_dir}/target/usr"
      printf 'LD_LIBRARY_PATH=%s\n' "${toolchain_dir}/target/usr/lib64:${toolchain_dir}/${target}/lib${LD_LIBRARY_PATH:+":${LD_LIBRARY_PATH:-}"}" >>"${GITHUB_ENV}"
      ;;
    *) sysroot_dir="${toolchain_dir}/${target}" ;;
  esac
  case "${target}" in
    *-freebsd* | *-openbsd* | *-dragonfly* | *-illumos) ;; # Handled before copying the toolchain.
    wasm32-wasip[2-3])
      printf 'CC_%s=%s-clang\nCXX_%s=%s-clang++\n' "${target_lower}" "${target}" "${target_lower}" "${target}" >>"${GITHUB_ENV}"
      set_llvm_binutils
      ;;
    wasm32-wasi)
      # Do not use prefixed Clang for wasi due to rustc 1.68.0 bug: https://github.com/rust-lang/rust/pull/109156
      set_clang ''
      set_llvm_binutils
      ;;
    *)
      if type -P "${target}-gcc" >/dev/null; then
        set_gcc "${target}-"
        set_gnu_binutils "${target}-"
      elif type -P "${target}-clang" >/dev/null; then
        set_clang "${target}-"
        set_llvm_binutils
      else
        bail "internal error: no linker found for ${target}"
      fi
      ;;
  esac
  printf '::endgroup::\n'
}
install_linux_gnu_toolchain() {
  # https://github.com/taiki-e/rust-cross-toolchain/blob/a92f4cc85408460235b024933451f0350e08b726/docker/linux-gnu.sh
  case "${target}" in
    # (tier3) Toolchains for aarch64_be-linux-gnu/armeb-linux-gnueabi/riscv32-linux-gnu is not available in APT.
    # https://github.com/taiki-e/rust-cross-toolchain/blob/a92f4cc85408460235b024933451f0350e08b726/docker/linux-gnu.sh#L17
    aarch64_be-unknown-linux-gnu | armeb-unknown-linux-gnueabi* | csky-unknown-linux-gnuabiv2 | csky-unknown-linux-gnuabiv2hf | riscv32gc-unknown-linux-gnu | loongarch64-unknown-linux-gnu)
      reject_package_input_option
      # https://github.com/taiki-e/rust-cross-toolchain/blob/92714d16741cf5328874c9e7a396ef5dc3ddf2b5/tools/build-docker.sh#L205
      if [[ "${host_arch}" != x86_64 ]]; then
        bail "${target} toolchain is only available on x86_64 Linux"
      fi
      install_rust_cross_toolchain
      ;;
    arm-unknown-linux-gnueabihf)
      # (tier2) Ubuntu's gcc-arm-linux-gnueabihf is v7
      # https://github.com/taiki-e/rust-cross-toolchain/blob/a92f4cc85408460235b024933451f0350e08b726/docker/linux-gnu.sh#L55
      bail "target '${target}' not yet supported; consider using armv7-unknown-linux-gnueabihf for testing armhf or arm-unknown-linux-gnueabi for testing Armv6"
      ;;
    *) install_linux_gnu_apt_toolchain ;;
  esac
}
install_linux_gnu_apt_toolchain() {
  local cc_target apt_target multilib='' dpkg_arch
  case "${target}" in
    arm*hf | thumb*hf) cc_target=arm-linux-gnueabihf ;;
    arm* | thumb*) cc_target=arm-linux-gnueabi ;;
    riscv*)
      cc_target="${target/gc-unknown/}"
      cc_target="${cc_target/a23-unknown/}"
      ;;
    sparc-*)
      # Toolchain for sparc-linux-gnu is not available in APT,
      # but we can use -m32 with sparc64-linux-gnu multilib.
      reject_package_input_option
      cc_target=sparc-linux-gnu
      apt_target=sparc64-linux-gnu
      multilib=1
      ;;
    *) cc_target="${target/-unknown/}" ;;
  esac
  apt_target="${apt_target:-"${cc_target/i586/i686}"}"
  case "${target}" in
    aarch64*ilp32 | arm64*ilp32) dpkg_arch=arm64ilp32 ;;
    aarch64* | arm64*) dpkg_arch=arm64 ;;
    alpha-*) dpkg_arch=alpha ;;
    arc-*) dpkg_arch=arc ;;
    arm*hf | thumb*hf) dpkg_arch=armhf ;;
    arm* | thumb*) dpkg_arch=armel ;;
    i?86-*) dpkg_arch=i386 ;;
    ia64-*) dpkg_arch=ia64 ;;
    hppa-*) dpkg_arch=hppa ;;
    loongarch64*) dpkg_arch=loong64 ;;
    m68k-*) dpkg_arch=m68k ;;
    mips-*) dpkg_arch=mips ;;
    mips64-*n32) dpkg_arch=mipsn32 ;;
    mips64-*) dpkg_arch=mips64 ;;
    mips64el-*n32) dpkg_arch=mipsn32el ;;
    mips64el-*) dpkg_arch=mips64el ;;
    mipsel-*) dpkg_arch=mipsel ;;
    mipsisa32r6-*) dpkg_arch=mipsr6 ;;
    mipsisa32r6el-*) dpkg_arch=mipsr6el ;;
    mipsisa64r6-*n32) dpkg_arch=mipsn32r6 ;;
    mipsisa64r6-*) dpkg_arch=mips64r6 ;;
    mipsisa64r6el-*n32) dpkg_arch=mipsn32r6el ;;
    mipsisa64r6el-*) dpkg_arch=mips64r6el ;;
    powerpc-*spe) dpkg_arch=powerpcspe ;;
    powerpc-*) dpkg_arch=powerpc ;;
    powerpc64-*) dpkg_arch=ppc64 ;;
    powerpc64le-*) dpkg_arch=ppc64el ;;
    riscv32*) dpkg_arch=riscv32 ;;
    riscv64*) dpkg_arch=riscv64 ;;
    s390x*) dpkg_arch=s390x ;;
    sh*) dpkg_arch=sh4 ;;
    sparc-*) dpkg_arch=sparc ;;
    sparc64-*) dpkg_arch=sparc64 ;;
    x86_64*x32) dpkg_arch=x32 ;;
    x86_64*) dpkg_arch=amd64 ;;
  esac
  if [[ ${#packages[@]} -gt 0 ]]; then
    dpkg_add_architecture="${dpkg_arch}"
    for package in "${packages[@]}"; do
      apt_packages+=("${package}:${dpkg_arch}")
    done
  fi
  if [[ -z "${use_qemu_user}" && "${host_arch}" == aarch64 ]]; then
    case "${target}" in
      arm* | thumb*)
        if [[ ! -f "/usr/lib/${apt_target}/libstdc++.so.6" ]]; then
          dpkg_add_architecture="${dpkg_arch}"
          # TODO: can we reduce the setup time by providing an option to skip installing packages for C++?
          # TODO: other lang?
          apt_packages+=("libstdc++6:${dpkg_arch}")
        fi
        case "${target}" in
          arm-* | armv6*)
            # abi.cp15_barrier is set to 1 by default on AArch64 Linux.
            # https://github.com/rust-lang/rust/issues/60605
            sudo tee -- /proc/sys/abi/cp15_barrier <<<"2"
            ;;
        esac
        ;;
    esac
  fi
  if [[ -n "${multilib:-}" ]] || ! type -P "${apt_target}-g++" >/dev/null; then
    # TODO: can we reduce the setup time by providing an option to skip installing packages for C++?
    # TODO: other lang? https://packages.ubuntu.com/search?lang=en&suite=noble&arch=any&searchon=names&keywords=13-aarch64-linux-gnu
    apt_packages+=("g++-${multilib:+multilib-}${apt_target/_/-}")
  fi
  # https://github.com/taiki-e/rust-cross-toolchain/blob/fcb7a7e6ca14333d93c528f34a1def5a38745b3a/docker/test/entrypoint.sh
  sysroot_dir="/usr/${apt_target}"
  case "${target}" in
    sparc-*) set_gcc "${target}-" ;;
    *) set_gcc "${apt_target}-" ;;
  esac
  set_gnu_binutils "${apt_target}-"
  case "${target}" in
    sparc-unknown-linux-gnu)
      toolchain_dir=/usr
      mkdir -p -- "${runner_tmp}/bin"
      local common_flags="-m32 -mv8plus -L${toolchain_dir}/${apt_target}/lib32"
      cat >"${runner_tmp}/bin/${target}-gcc" <<EOF
#!/bin/sh
set -eu
exec ${toolchain_dir}/bin/${apt_target}-gcc ${common_flags} "\$@"
EOF
      cat >"${runner_tmp}/bin/${target}-g++" <<EOF
#!/bin/sh
set -eu
exec ${toolchain_dir}/bin/${apt_target}-g++ ${common_flags} "\$@"
EOF
      printf '%s\n' "${runner_tmp}/bin" >>"${GITHUB_PATH}"
      chmod +x "${runner_tmp}/bin/${target}-gcc" "${runner_tmp}/bin/${target}-g++"
      # /usr/lib/${apt_target}/pkgconfig contains sparc64 libraries.
      ;;
    *)
      cat >>"${GITHUB_ENV}" <<EOF
PKG_CONFIG_PATH=/usr/lib/${apt_target}/pkgconfig:${PKG_CONFIG_PATH:-}
PKG_CONFIG_SYSROOT_DIR=${sysroot_dir}
EOF
      ;;
  esac
}
install_linux_musl_toolchain() {
  # NB: Sync musl version with readme.
  if [[ "${rustc_minor_version}" -ge 71 ]]; then
    # Rust 1.71 increased version used for prebuilt artifacts to 1.2: https://github.com/rust-lang/rust/pull/107129
    sys_version=1.2
  else
    case "${target}" in
      hexagon-*) sys_version=1.2 ;;
      *) sys_version=1.1 ;;
    esac
  fi
  install_rust_cross_toolchain
}
install_android_toolchain() {
  [[ "${host_arch}" == x86_64 ]] || bail "the Android NDK requires an x86_64 Linux host"
  if ! type -P curl >/dev/null; then
    apt_packages+=(ca-certificates curl)
  fi
  if ! type -P unzip >/dev/null; then
    apt_packages+=(unzip)
  fi
  if [[ "${runner}" != none ]] && ! type -P e2cp >/dev/null; then
    apt_packages+=(e2tools)
  fi
  install_apt_packages
  # NB: Sync default API level with readme.
  local ndk_version
  if [[ "${target}" == riscv64-linux-android ]]; then
    ndk_version=r27d
    api_level="${api_level:-35}"
  elif [[ "${rustc_minor_version}" -ge 82 ]]; then
    # https://github.com/rust-lang/rust/pull/120593
    ndk_version=r26d
    api_level="${api_level:-21}"
  else
    ndk_version=r25b
    case "${target}" in
      arm* | thumb* | i686-*) api_level="${api_level:-19}" ;;
      *) api_level="${api_level:-21}" ;;
    esac
  fi
  toolchain_dir="${runner_tmp}/${target}"
  local file="android-ndk-${ndk_version}-linux.zip"
  pushd -- "${tmp}" >/dev/null
  download_and_checksum "android-ndk/${ndk_version}" \
    -O "https://dl.google.com/android/repository/${file}"
  unzip -q "${file}" "android-ndk-${ndk_version}/toolchains/llvm/prebuilt/linux-x86_64/*"
  mv -- "android-ndk-${ndk_version}/toolchains/llvm/prebuilt/linux-x86_64" "${toolchain_dir}"
  popd >/dev/null
  sysroot_dir="${toolchain_dir}/sysroot"
  case "${target}" in
    arm* | thumb*) cc_target="armv7a-linux-androideabi${api_level}" ;;
    *) cc_target="${target}${api_level}" ;;
  esac
  local tool
  for tool in "${cc_target}-clang"{,++} clang clang++ llvm-{ar,ranlib,nm,strip,objcopy,objdump,readelf}; do
    [[ -f "${toolchain_dir}/bin/${tool}" && -x "${toolchain_dir}/bin/${tool}" ]] || bail "Android NDK ${ndk_version} does not provide '${tool}' for '${target}'"
  done
  # CMake looks for these prefixed tools for Clang IPO.
  for tool in llvm-ar llvm-ranlib; do
    ln -s -- "${tool}" "${toolchain_dir}/bin/${cc_target}-${tool}"
  done
  export PATH="${toolchain_dir}/bin:${PATH}"
  printf '%s\n' "${toolchain_dir}/bin" >>"${GITHUB_PATH}"
  set_clang "${toolchain_dir}/bin/${cc_target}-"
  set_llvm_binutils "${toolchain_dir}/bin/"
  # https://dl.google.com/android/repository/sys-img/android/sys-img.xml
  case "${runner}" in
    none) ;;
    *)
      sudo mkdir -p -- /system/{bin,lib,lib64}
      # /data may conflict with the existing directory.
      data_dir="${runner_tmp}/data"
      mkdir -p -- "${data_dir}"
      lib_target="${target}"
      prefix=''
      img_api_level=24
      case "${target}" in
        aarch64*)
          arch=arm64-v8a
          prefix='64'
          revision=r09
          ;;
        arm* | thumb*)
          lib_target=arm-linux-androideabi
          arch=armeabi-v7a
          revision=r07
          ;;
        i686-*)
          arch=x86
          revision=r08
          ;;
        x86_64*)
          arch=x86_64
          prefix='64'
          revision=r08
          ;;
        *) bail "unrecognized target '${target}'" ;;
      esac
      file="${arch}-${img_api_level}_${revision}.zip"
      pushd -- "${tmp}" >/dev/null
      # Note that due to the Android SDK license, rust-cross-toolchain cannot redistribute sys-img distributed by Google.
      download_and_checksum "android-sys-img/${arch}-${img_api_level}_${revision}" \
        -O "https://dl.google.com/android/repository/sys-img/android/${file}"
      unzip -q "${file}" "${arch}/system.img"
      for bin in "linker${prefix}" sh; do
        sudo e2cp -p "${arch}/system.img:/bin/${bin}" "/system/bin/"
      done
      for lib in "${toolchain_dir}/sysroot/usr/lib/${lib_target}/${img_api_level}"/*.so; do
        sudo e2cp -p "${arch}/system.img:/lib${prefix}/${lib##*/}" "/system/lib${prefix}/"
      done
      sudo cp -- "${toolchain_dir}/sysroot/usr/lib/${lib_target}/libc++_shared.so" "/system/lib${prefix}/"
      popd >/dev/null
      cat >>"${GITHUB_ENV}" <<EOF
ANDROID_DATA=${data_dir}
ANDROID_DNS_MODE=local
ANDROID_ROOT=/system
TMPDIR=/tmp
EOF
      ;;
  esac
}
install_freebsd_toolchain() {
  # TODO: warn unsupported versions.
  if [[ -z "${sys_version}" ]]; then
    # FreeBSD have binary compatibility with previous releases.
    # Therefore, the default is the minimum supported version.
    # NB: Sync default version with readme.
    if [[ "${rustc_minor_version}" -ge 97 ]]; then
      # Rust 1.97 increased version used for prebuilt artifacts to 14: https://github.com/rust-lang/rust/pull/156607
      sys_version=14
    else
      case "${target}" in
        powerpc* | riscv64*) sys_version=13 ;;
        *) sys_version=12 ;;
      esac
    fi
  fi
  install_rust_cross_toolchain
  cc_target="${target/riscv64gc/riscv64}${sys_version}"
  install_bsd_runner
}
install_netbsd_toolchain() {
  # TODO: warn unsupported versions.
  if [[ -z "${sys_version}" ]]; then
    # NetBSD have binary compatibility with previous releases.
    # Therefore, the default is the minimum supported version.
    # NB: Sync default version with readme.
    if [[ "${target}" == riscv64* ]]; then
      sys_version=11
    elif [[ "${rustc_minor_version}" -ge 99 ]]; then
      # Rust 1.99 increased version used for prebuilt artifacts to 10: https://github.com/rust-lang/rust/pull/158734
      sys_version=10
    elif [[ "${rustc_minor_version}" -ge 67 ]]; then
      # Rust 1.67 increased version used for prebuilt artifacts to 9: https://github.com/rust-lang/rust/pull/103709
      case "${target}" in
        aarch64_be-*) sys_version=10 ;;
        *) sys_version=9 ;;
      esac
    else
      case "${target}" in
        aarch64_be-*) sys_version=10 ;;
        aarch64-*) sys_version=9 ;;
        *) sys_version=8 ;;
      esac
    fi
  fi
  install_rust_cross_toolchain
  install_bsd_runner
}
install_openbsd_toolchain() {
  # Keep the toolchain and guest on the same OpenBSD release.
  sys_version=8.0
  install_rust_cross_toolchain
  cc_target="${target}${sys_version}"
  install_bsd_runner
}
install_dragonfly_toolchain() {
  sys_version=6
  install_rust_cross_toolchain
  cc_target="${target}"
  install_bsd_runner
}
install_illumos_toolchain() {
  if [[ "${target}" == x86_64-* && "${host_arch}" != x86_64 ]]; then
    bail "the x86_64 illumos toolchain is only available on x86_64 Linux"
  fi
  install_rust_cross_toolchain
  install_illumos_runner
}
install_fuchsia_toolchain() {
  local arch product
  case "${target}" in
    aarch64-unknown-fuchsia)
      arch=arm64
      product=8671107542276976257/product_bundles/terminal.qemu-arm64
      ;;
    x86_64-unknown-fuchsia)
      arch=x64
      product=8671107542276976241/product_bundles/terminal.x64
      ;;
  esac
  case "${runner}" in
    '' | none) ;;
    qemu-system)
      [[ "${host_arch}" == x86_64 ]] || bail "the Fuchsia emulator requires an x86_64 Linux host"
      [[ -z "${INPUT_QEMU}" ]] || bail "specifying the QEMU version is not supported for ${target}"
      if [[ "${arch}" == x64 && "${RUNNER_ENVIRONMENT:-}" == github-hosted && -e /dev/kvm && ! -w /dev/kvm ]]; then
        enable_kvm || warn "could not enable KVM, using software emulation"
      fi
      add_runner_packages jq openssh-client util-linux
      ;;
    *) reject_runner_input_option ;;
  esac
  printf '::group::Install Fuchsia SDK\n'
  add_runner_packages ca-certificates curl unzip
  install_apt_packages
  # https://storage.googleapis.com/fuchsia/development/33.20260909.5.1/product_bundles.json
  local version=33.20260909.5.1
  toolchain_dir="${runner_tmp}/${target}"
  sysroot_dir="${toolchain_dir}/sdk/arch/${arch}/sysroot"
  cc_target="${target}"
  mkdir -p -- "${toolchain_dir}/bin"
  pushd -- "${tmp}" >/dev/null
  local sdk_pid
  download_and_checksum "fuchsia/${version}-sdk" -o sdk.zip \
    "https://chrome-infra-packages.appspot.com/dl/fuchsia/sdk/core/linux-amd64/+/version:${version}" &
  sdk_pid=$!
  if [[ "${runner}" == qemu-system ]]; then
    (
      local checksum="${GITHUB_ACTION_PATH}/hashes/fuchsia/${version}-${arch}.sha256" file
      mkdir -p -- "${toolchain_dir}/product-bundle"/{system_a,virtual_devices}
      CDPATH='' cd -P -- "${toolchain_dir}/product-bundle"
      # Download only the boot files used by ffx emu start.
      while LC_ALL=C IFS=' ' read -r _ file; do
        retry curl --proto '=https' --tlsv1.2 -fsSL --retry 10 -o "${file}" \
          "https://storage.googleapis.com/fuchsia-public-artifacts-release/builds/${product}/${file}"
      done <"${checksum}"
      sha256sum -c "${checksum}" >/dev/null
    ) &
    wait_for_downloads "${sdk_pid}" "$!"
  else
    wait "${sdk_pid}"
  fi
  # The archive also contains debug symbols and emulators for other hosts.
  local files=("arch/${arch}/sysroot/*" "arch/${arch}/lib/*.so" LICENSE NOTICE.fuchsia COPYRIGHT.musl)
  if [[ "${runner}" == qemu-system ]]; then
    files+=(
      "arch/${arch}/dist/libfdio.so" 'meta/*' version_history.json
      'tools/x64/ffx*' 'tools/x64/*-meta.json' tools/x64/{cmc,zbi,fvm,symbolizer}
      # ffx locates the emulator directory via qemu-system-x86_64 even for arm64.
      tools/x64/qemu_internal/bin/{qemu-system-x86_64,qemu-img}
      'tools/x64/qemu_internal/share/qemu/*' "tools/qemu_uefi_internal/${arch}*"
    )
    if [[ "${arch}" == arm64 ]]; then
      files+=(tools/x64/qemu_internal/bin/qemu-system-aarch64)
    fi
  fi
  unzip -q sdk.zip "${files[@]}" -x 'tools/x64/qemu_internal/share/qemu/*.fd' -d "${toolchain_dir}/sdk"
  rm -- sdk.zip
  popd >/dev/null
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/fuchsia/linker.sh" "${toolchain_dir}/bin/${target}-linker"
  printf '%s\n' "${toolchain_dir}/bin" >>"${GITHUB_PATH}"
  printf 'CARGO_TARGET_%s_LINKER=%s-linker\n' "${target_upper}" "${target}" >>"${GITHUB_ENV}"
  printf '::endgroup::\n'
  if [[ "${runner}" == qemu-system ]]; then
    printf '::group::Install %s runner\n' "${target}"
    install -m 0644 -- "${GITHUB_ACTION_PATH}/runner/host.sh" "${toolchain_dir}/host.sh"
    install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/fuchsia/runner.sh" "${toolchain_dir}/bin/${target}-qemu-system-runner"
    printf 'CARGO_TARGET_%s_RUNNER=%s-qemu-system-runner\n' "${target_upper}" "${target}" >>"${GITHUB_ENV}"
    printf '::endgroup::\n'
  fi
}
install_wasi_toolchain() {
  install_rust_cross_toolchain
  # https://github.com/taiki-e/rust-cross-toolchain/blob/fcb7a7e6ca14333d93c528f34a1def5a38745b3a/docker/test/entrypoint.sh#L174
  printf 'CXXSTDLIB=c++\n' >>"${GITHUB_ENV}"
  case "${runner}" in
    '' | wasmtime)
      printf '%s\n' "CARGO_TARGET_${target_upper}_RUNNER=${target}-runner" >>"${GITHUB_ENV}"
      x wasmtime --version
      case "${target}" in
        # wasm-component-ld writes p2/p3 components without the executable bit.
        wasm32-wasip[2-3]) ;;
        *)
          runner_path="${toolchain_dir}/bin/${target}-runner"
          register_binfmt wasmtime
          ;;
      esac
      ;;
    none) ;;
    *) reject_runner_input_option ;;
  esac
}
install_windows_gnu_toolchain() {
  local arch="${target%%-*}"
  case "${target}" in
    *-gnullvm*) install_rust_cross_toolchain ;;
    *)
      apt_target="${arch}-w64-mingw32"
      apt_packages+=("g++-mingw-w64-${arch/_/-}-posix")
      sysroot_dir="/usr/${apt_target}"
      set_gcc "${apt_target}-" '-posix'
      set_gnu_binutils "${apt_target}-"
      ;;
  esac
  case "${runner}" in
    none) ;;
    *)
      printf '%s\n' "CARGO_TARGET_${target_upper}_RUNNER=${target}-runner" >>"${GITHUB_ENV}"
      case "${target}" in
        aarch64* | arm64*)
          wine_root=/opt/wine-arm64
          wine_exe="${wine_root}"/bin/wine
          qemu_arch=aarch64
          if [[ -n "${INPUT_WINE:-}" ]]; then
            warn "specifying Wine version for AArch64 Windows is not yet supported"
          fi
          case "${runner}" in
            '' | wine) ;;
            wine@*) bail "specifying Wine version for AArch64 Windows is not yet supported" ;;
            *) reject_runner_input_option ;;
          esac
          sudo cp -- "${wine_root}"/lib/ld-linux-aarch64.so.1 /lib/
          qemu_version="${INPUT_QEMU:-"${default_qemu_version}"}"
          install_qemu_user
          x "${wine_exe}" --version
          wineboot="${wine_root}/bin/wineserver"
          ;;
        i686-* | x86_64*)
          wine_exe=wine
          # https://gitlab.winehq.org/wine/wine/-/wikis/Debian-Ubuntu
          # https://gitlab.winehq.org/wine/wine/-/wikis/Wine-User's-Guide#wine-from-winehq
          codename=$(grep -E '^VERSION_CODENAME=' /etc/os-release | cut -d= -f2)
          id=$(grep -E '^ID=' /etc/os-release | cut -d= -f2)
          version_id=$(grep -E '^VERSION_ID=' /etc/os-release | cut -d= -f2)
          version_id="${version_id//\"/}"
          case "${runner}" in
            '' | wine) wine_version="${INPUT_WINE:-"${default_wine_version}"}" ;;
            wine@*) wine_version="${runner#*@}" ;;
            *) reject_runner_input_option ;;
          esac
          case "${id}:${version_id}" in
            ubuntu:1?.* | ubuntu:2[0-4].* | ubuntu:25.04 | debian:[0-9] | debian:1[0-3])
              sudo dpkg --add-architecture i386
              ;;
          esac
          if [[ "${codename}" == 'resolute' ]] && [[ "${wine_version}" == '10.0.0.0' ]]; then
            apt_packages+=(wine wine64)
          elif [[ "${codename}" =~ 'noble' ]] && [[ "${wine_version}" == '9.0.0.0' ]]; then
            # winehq supports Ubuntu 24.04 but Wine 9.0.0 is not available in it
            # https://dl.winehq.org/wine-builds/ubuntu/dists/noble/main/binary-amd64
            apt_packages+=(wine wine32 wine64)
          else
            distro=$(grep -E '^ID=' /etc/os-release | cut -d= -f2)
            sudo mkdir -pm755 -- /etc/apt/keyrings
            if ! type -P curl >/dev/null; then
              apt_packages+=(ca-certificates curl)
              install_apt_packages
            fi
            retry curl --proto '=https' --tlsv1.2 -fsSL --retry 10 https://dl.winehq.org/wine-builds/winehq.key \
              | sudo tee -- /etc/apt/keyrings/winehq-archive.key >/dev/null
            retry curl --proto '=https' --tlsv1.2 -fsSLR --retry 10 \
              "https://dl.winehq.org/wine-builds/${distro}/dists/${codename}/winehq-${codename}.sources" \
              | sudo tee -- "/etc/apt/sources.list.d/winehq-${codename}.sources" >/dev/null
            if [[ "${wine_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
              wine_branch=stable
            elif [[ "${wine_version}" =~ ^[0-9]+\.[0-9]+$ ]]; then
              wine_branch=devel
            else
              bail "unrecognized Wine version '${wine_version}'"
            fi
            # The suffix is 1 in most cases, rarely 2.
            # https://dl.winehq.org/wine-builds/ubuntu/dists/noble/main/binary-amd64
            # https://dl.winehq.org/wine-builds/ubuntu/dists/jammy/main/binary-amd64
            # https://dl.winehq.org/wine-builds/ubuntu/dists/focal/main/binary-amd64
            wine_build_suffix=1
            apt_packages+=(
              "winehq-${wine_branch}=${wine_version}~${codename}-${wine_build_suffix}"
              "wine-${wine_branch}=${wine_version}~${codename}-${wine_build_suffix}"
              "wine-${wine_branch}-amd64=${wine_version}~${codename}-${wine_build_suffix}"
              "wine-${wine_branch}-i386=${wine_version}~${codename}-${wine_build_suffix}"
              "wine-${wine_branch}-dev=${wine_version}~${codename}-${wine_build_suffix}"
            )
          fi
          install_apt_packages
          x wine --version
          wineboot=wineboot
          ;;
        *) bail "internal error: unrecognized target '${target}'" ;;
      esac
      case "${target}" in
        *-gnullvm*) winepath="${toolchain_dir}/${target}/bin" ;;
        *)
          gcc_lib=$(basename -- "$(ls -d -- "/usr/lib/gcc/${apt_target}"/*posix)")
          winepath="/usr/lib/gcc/${apt_target}/${gcc_lib};/usr/${apt_target}/lib"
          ;;
      esac
      mkdir -p -- "${runner_tmp}/home/.wine" "${runner_tmp}/bin"
      if ! HOME="${runner_tmp}/home" WINEPREFIX="${runner_tmp}/home/.wine" "${wineboot}" >"${tmp}/wineboot.log" 2>&1; then
        cat -- "${tmp}/wineboot.log" >&2
        bail "failed to initialize Wine"
      fi
      runner_path="${runner_tmp}/bin/${target}-runner"
      cat >"${runner_path}" <<EOF
#!/bin/sh
set -eu
HOME=\$(CDPATH='' cd -P -- "\$(dirname -- "\$0")/../home" && pwd)
export HOME WINEPREFIX="\${HOME}/.wine"
export WINEPATH="${winepath};\${WINEPATH:-}"
exec ${wine_exe} "\$@"
EOF
      chmod +x "${runner_path}"
      printf '%s\n' "${runner_tmp}/bin" >>"${GITHUB_PATH}"
      register_binfmt wine
      ;;
  esac
}
install_windows_gnullvm_toolchain() {
  if [[ -z "${host_arch}" ]]; then
    bail "unsupported runner.arch '${RUNNER_ARCH}'"
  fi
  # https://github.com/taiki-e/rust-cross-toolchain/blob/HEAD/docker/windows-gnullvm.Dockerfile
  local toolchain_version=20240619
  local ext=zip
  local toolchain_host="${host_arch}"
  pushd -- "${tmp}" >/dev/null
  download_and_checksum "llvm-mingw/${toolchain_version}-${toolchain_host}" \
    -o "llvm-mingw.${ext}" "https://github.com/mstorsjo/llvm-mingw/releases/download/${toolchain_version}/llvm-mingw-${toolchain_version}-ucrt-${toolchain_host}.${ext}"
  popd >/dev/null
  toolchain_dir="${runner_tmp}/llvm-mingw-${toolchain_version}-ucrt-${toolchain_host}"
  local cc_target="${target%%-*}-w64-mingw32"
  sysroot_dir="${toolchain_dir}/${cc_target}"
  pushd -- "${runner_tmp}" >/dev/null
  7z x "${tmp}/llvm-mingw.${ext}" -bso0 -bsp0
  cygpath -w "${toolchain_dir}/bin" >>"${GITHUB_PATH}"
  popd >/dev/null
}

install_qemu_user() {
  if [[ -z "${host_arch}" ]]; then
    bail "unsupported runner.arch '${RUNNER_ARCH}'"
  fi
  printf '::group::Instal QEMU\n'
  if [[ -z "${rust_cross_toolchain_used:-}" ]]; then
    qemu_bin_dir=/usr/bin
  else
    qemu_bin_dir="${toolchain_dir}/bin"
    rm -f -- "${qemu_bin_dir}/qemu-${qemu_arch}"
  fi
  local qemu_full_version=''
  local qemu_hash=''
  case "${qemu_version}" in
    # https://github.com/taiki-e/qemu/releases
    11.2) qemu_full_version=11.2.0-patched.1 ;;
    11.1) qemu_full_version=11.1.4-patched.0 ;;
    # https://github.com/taiki-e/dockerfiles/pkgs/container/qemu-user/versions?filters%5Bversion_type%5D=tagged
    11.0) qemu_hash='d87d30c9b45199cc23eaa2250eff0e367a17eec30810452fb88393855d283a1e' ;;
    10.2) qemu_hash='89dd407559782f8b6f3f215947ab85602ecce13fb307e973750f1c62056b571d' ;;
    10.1) qemu_hash='22e4382a45e0df99c27712c9fae301efcc0ffccff28b7277c718c2c87e654d25' ;;
    10.0) qemu_hash='767e2847a2b4fa28afe3b6d29eb7e6bea11c44235198d9adb0b2dd8cff208bdb' ;;
    9.2) qemu_hash='e176fafe81302a925c93426737002df75e1f2f3304d511b75ccde5b54aeb65f2' ;;
    9.1) qemu_hash='9193b953d61d79a9845ccfaba5c277e97f06be938f579b3808aacb98d24ad718' ;;
    9.0)
      case "${qemu_arch}" in
        # Use 9.0.2+ds-1 instead of 9.0.2+ds-2 for armeb. 9.0.2+ds-2 is broken for them.
        armeb) qemu_hash=5f5b065ca1db760f33def2602f4f8468f91fd9b11c48393c5d6cd0553800df82 ;;
        cskyv2) qemu_full_version=9.0.0-xuantie-patched.1 ;;
        *) qemu_hash='60a817dfcbede362e791b125ff03e2ca404af7fc9ea28340ca6a3a0c86bfa529' ;;
      esac
      ;;
    8.2) qemu_hash='fe33e36ded2b4feff11b393398a2f7b2b010d8689447d8da298da7a9fe41bf96' ;;
    8.1) qemu_hash='9df64a1e67dbf84239e63e4795e47fe44ee0902fe914f1c7e1fbb45ffbba793b' ;;
    8.0)
      qemu_hash='e5f83b2cb863229f1f1ecfec352a8d3f8550760e235f58c6beb2cb74d62d856d'
      if [[ "${qemu_arch}" == 'ppc64'* ]]; then
        # Use 8.0.2 instead of 8.0.3 for ppc64{,le}. 8.0.3 is broken for them due to incomplete backport of 8.1 patches.
        qemu_hash='552a32adda13312fe6a33cf09855ebe46c8de52df927c86f14f727cbe574c7c9'
      fi
      ;;
    7.2) qemu_hash='82aaeb97da6df622679540bb386b6cf7444605f58b55bdbb9326712f2aba8187' ;;
    *)
      if [[ ! "${qemu_version}" =~ ^[0-9]+\.[0-9]+$ ]]; then
        bail "invalid QEMU version '${qemu_version}'; supported format is <major>.<minor>"
      fi
      bail "unsupported QEMU version '${qemu_version}'"
      ;;
  esac
  if [[ -n "${qemu_full_version}" ]]; then
    if ! type -P curl >/dev/null || ! type -P tar >/dev/null || ! type -P zstd >/dev/null; then
      apt_packages+=(ca-certificates curl tar zstd)
      install_apt_packages
    fi
    pushd -- "${tmp}" >/dev/null
    download_and_checksum "qemu-user/${qemu_full_version}-${host_arch}" \
      -o qemu-user.tar.zst "https://github.com/taiki-e/qemu/releases/download/v${qemu_full_version}/qemu-user-${host_arch}-linux.tar.zst"
    # tar xf on ubuntu 18.04 doesn't recognize tar.zstd.
    zstd -dc qemu-user.tar.zst | tar xf - "qemu-user/bin/qemu-${qemu_arch}"
    sudo mv -- "qemu-user/bin/qemu-${qemu_arch}" "${qemu_bin_dir}"/
    popd >/dev/null
  else
    # TODO: move old versions to https://github.com/taiki-e/qemu?
    install_docker
    retry docker create --name qemu-user "ghcr.io/taiki-e/qemu-user@sha256:${qemu_hash:?}"
    docker cp -- "qemu-user:/usr/bin/qemu-${qemu_arch}" "${tmp}/qemu-${qemu_arch}"
    docker rm -f -- qemu-user >/dev/null
    sudo mv -- "${tmp}/qemu-${qemu_arch}" "${qemu_bin_dir}"/
  fi
  x "qemu-${qemu_arch}" --version
  printf '::endgroup::\n'
}
install_qemu_system() {
  local image_dir="$1" qemu_arch="$2"
  mkdir -p -- "${image_dir}"
  install -m 0644 -- "${GITHUB_ACTION_PATH}"/runner/{host,qemu-system}.sh "${image_dir}/"
  local qemu_full_version=11.2.0-patched.1
  pushd -- "${tmp}" >/dev/null
  download_and_checksum "qemu-system/${qemu_full_version}-${host_arch}" \
    -o qemu-system.tar.zst "https://github.com/taiki-e/qemu/releases/download/v${qemu_full_version}/qemu-system-${host_arch}-linux.tar.zst"
  # The EDK2 flash images alone take over 230 MiB. Only the arm64
  # FreeBSD and OpenBSD CDs use UEFI, with no writable variable store.
  local firmware=(--exclude='edk2-*.fd' qemu/share/qemu)
  case "${target}" in
    aarch64-unknown-freebsd | aarch64-unknown-openbsd)
      firmware=(qemu/share/qemu/edk2-aarch64-code.fd qemu/share/qemu/edk2-licenses.txt)
      ;;
  esac
  zstd -dc qemu-system.tar.zst | tar xf - -C "${image_dir}" "${firmware[@]}" "qemu/bin/qemu-system-${qemu_arch}"
  popd >/dev/null
  x "${image_dir}/qemu/bin/qemu-system-${qemu_arch}" --version
}
enable_kvm() {
  # https://github.blog/changelog/2024-04-02-github-actions-hardware-accelerated-android-virtualization-now-available/
  sudo tee -- /etc/udev/rules.d/99-kvm4all.rules <<<'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' || return 1
  sudo udevadm control --reload-rules || return 1
  sudo udevadm trigger --name-match=kvm
}
install_freebsd_image() {
  local image_dir="$1" arch="$2" version=15.2-RELEASE machine
  local files=(base.txz kernel.txz) boot=()
  case "${arch}" in
    amd64) machine=amd64 ;;
    aarch64) machine=arm64 ;;
    powerpc64 | powerpc64le) machine=powerpc ;;
  esac
  if [[ "${target}" == i686-* ]]; then
    files+=(lib32.txz)
  fi
  local url="https://download.freebsd.org/ftp/releases/${machine}/${arch}/${version}"
  mkdir -- "${tmp}/freebsd-vm"
  pushd -- "${tmp}/freebsd-vm" >/dev/null
  download_bsd_sets "freebsd/${version}-${arch}" "${url}" "${files[@]}"

  # Boot directly from the release sets, without a writable cloud image.
  mkdir -p -- root/{dev,mnt,root,tmp,var}
  tar --warning=no-unknown-keyword -xJf base.txz -C root --wildcards \
    --exclude='./usr/lib/libprivatell*' --exclude='./usr/lib/libprivateclang*' \
    ./bin ./sbin ./boot ./etc ./lib ./libexec ./usr/bin './usr/lib/lib*.so.*' ./usr/lib/i18n \
    ./usr/share/i18n ./usr/share/locale ./usr/share/zoneinfo
  tar --warning=no-unknown-keyword -xJf kernel.txz -C root ./boot/kernel/kernel
  if [[ "${target}" == i686-* ]]; then
    tar --warning=no-unknown-keyword -xJf lib32.txz -C root --wildcards './usr/lib32/lib*.so.*' ./usr/lib32/i18n
  fi
  cat >root/boot/loader.conf <<'EOF'
autoboot_delay="-1"
vfs.root.mountfrom="cd9660:/dev/cd0"
kern.cam.boot_delay="0"
EOF
  case "${machine}" in
    amd64)
      printf 'console="comconsole"\n' >>root/boot/loader.conf
      boot=(-b boot/cdboot -no-emul-boot)
      # The PC serial driver can still have output queued when the
      # test exits. Drain it before the host pauses or stops QEMU.
      "${toolchain_dir}/bin/${target}-clang" -x c - -o root/bin/drain-console <<'EOF'
#include <termios.h>
#include <unistd.h>

int main(void) {
    alarm(5);
    return tcdrain(STDOUT_FILENO) != 0;
}
EOF
      ;;
    arm64)
      mformat -i root/boot/efi.img -C -f 2880 ::
      mmd -i root/boot/efi.img ::/EFI ::/EFI/BOOT
      mcopy -i root/boot/efi.img root/boot/loader.efi ::/EFI/BOOT/BOOTAA64.EFI
      # Clear mtools' synthetic MBR so EDK2 gives loader.efi the CD device path.
      dd if=/dev/zero of=root/boot/efi.img bs=1 seek=446 count=64 conv=notrunc status=none
      boot=(-e boot/efi.img -no-emul-boot)
      ;;
    powerpc)
      # https://github.com/freebsd/freebsd-src/blob/releng/15.2/release/powerpc/mkisoimages.sh
      mkdir -p -- root/ppc/chrp
      cp -- root/boot/loader root/ppc/chrp/loader
      cat >root/ppc/bootinfo.txt <<'EOF'
<chrp-boot>
<description>FreeBSD</description>
<os-name>FreeBSD</os-name>
<boot-script>boot &device;:,\ppc\chrp\loader</boot-script>
</chrp-boot>
EOF
      ;;
  esac
  printf '/dev/cd0 / cd9660 ro 0 0\n' >root/etc/fstab
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/freebsd.sh" root/etc/rc
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/serve.sh" root/etc/serve.sh
  genisoimage -quiet -R -uid 0 -gid 0 -V FBSD "${boot[@]}" -o "${image_dir}/root.iso" root
  popd >/dev/null
}
install_netbsd_image() {
  local image_dir="$1" arch="$2" version=11.1 file
  local url="https://cdn.netbsd.org/pub/NetBSD/NetBSD-${version}/${arch}/binary"
  pushd -- "${tmp}" >/dev/null
  mkdir -- root
  case "${arch}" in
    amd64) file=sets/kern-MICROVM.tar.xz ;;
    evbarm-aarch64) file=kernel/netbsd-GENERIC64.img.gz ;;
  esac
  download_bsd_sets "netbsd/${version}-${arch}" "${url}" sets/base.tar.xz sets/etc.tar.xz "${file}"
  tar -xJf base.tar.xz -C root ./bin ./sbin ./lib ./libexec ./tmp ./mnt ./dev ./usr/bin ./usr/lib \
    ./usr/libexec/ld.elf_so ./usr/sbin/mtree ./usr/share/zoneinfo ./var/run ./var/tmp
  tar -xJf etc.tar.xz -C root ./etc ./dev
  case "${arch}" in
    amd64) tar -xJf "${file##*/}" -C "${image_dir}" ./netbsd ;;
    evbarm-aarch64) gzip -dc "${file##*/}" >"${image_dir}/netbsd" ;;
  esac
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/netbsd.sh" root/etc/rc
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/serve.sh" root/etc/serve.sh
  /usr/sbin/makefs -t ffs -B little "${image_dir}/disk" root
  popd >/dev/null
}
install_openbsd_image() {
  local image_dir="$1" arch="$2"
  local url="https://cdn.openbsd.org/pub/OpenBSD/${sys_version}/${arch}"
  local files=(bsd.mp base80.tgz) options=rockridge
  local fd=5632 random=11520 rsd0c=3330 sd1c=1090
  mkdir -- "${tmp}/openbsd-vm"
  pushd -- "${tmp}/openbsd-vm" >/dev/null
  case "${arch}" in
    amd64) files+=(cdbr cdboot) ;;
    arm64) files+=(cd80.iso) ;;
    powerpc64)
      fd=2048
      random=3072
      rsd0c=6658
      sd1c=834
      ;;
  esac
  download_bsd_sets "openbsd/${sys_version}-${arch}" "${url}" "${files[@]}"

  mkdir -p -- root/dev root/etc root/tmp root/mnt
  case "${arch}" in
    amd64)
      cp -- cdboot root/
      mv -- bsd.mp root/bsd
      printf 'stty com0 115200\nset tty com0\nboot /bsd\n' >root/etc/boot.conf
      options+=',bootimage=i386;cdbr,no-emul-boot'
      ;;
    arm64)
      # Reuse the EFI boot image and El Torito settings from the release CD.
      isoinfo -R -i cd80.iso -x "/${sys_version}/arm64/cdbr" >cdbr
      mv -- bsd.mp root/bsd
      printf 'boot /bsd\n' >root/etc/boot.conf
      options+=',bootimage=i386;cdbr'
      ;;
    powerpc64)
      # The PowerNV firmware loads the kernel directly.
      mv -- bsd.mp "${image_dir}/bsd.mp"
      ;;
  esac
  tar -xzf base80.tgz -C root --exclude='./usr/lib/libLLVM*' --wildcards \
    ./bin ./sbin ./etc/protocols ./etc/services ./usr/bin/env ./usr/bin/printf ./usr/bin/stat ./usr/bin/tr \
    ./usr/libexec/ld.so './usr/lib/lib*.so.*' ./var/sysmerge/etc.tgz
  tar -xzf root/var/sysmerge/etc.tgz -C root \
    ./etc/group ./etc/login.conf ./etc/passwd ./etc/pwd.db ./etc/spwd.db ./etc/ttys
  printf '127.0.0.1 localhost\n::1 localhost\n' >root/etc/hosts
  head -c 512 /dev/urandom >root/etc/random.seed
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/openbsd.sh" root/etc/rc
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/serve.sh" root/etc/serve.sh

  # Generate device nodes in the image without requiring root on the host.
  # Use each port's /dev/MAKEDEV numbers (64 minors per sd disk).
  cat >mtree <<EOF
. type=dir mode=0755 uid=0 gid=0
 dev type=dir mode=0755 uid=0 gid=0
  console type=char mode=0600 uid=0 gid=0 device=0
  tty type=char mode=0666 uid=0 gid=0 device=256
  stdin type=char mode=0666 uid=0 gid=0 device=${fd}
  stdout type=char mode=0666 uid=0 gid=0 device=$((fd + 1))
  stderr type=char mode=0666 uid=0 gid=0 device=$((fd + 2))
  null type=char mode=0666 uid=0 gid=0 device=514
  zero type=char mode=0666 uid=0 gid=0 device=524
  random type=char mode=0644 uid=0 gid=0 device=${random}
  urandom type=char mode=0644 uid=0 gid=0 device=${random}
  rsd0c type=char mode=0600 uid=0 gid=0 device=${rsd0c}
  sd1c type=block mode=0600 uid=0 gid=0 device=${sd1c}
 ..
 tmp type=dir mode=01777 uid=0 gid=0
 ..
..
EOF
  /usr/sbin/makefs -t cd9660 -o "${options}" -F mtree "${image_dir}/root.iso" root
  popd >/dev/null
}
install_dragonfly_image() {
  local image_dir="$1" version=6.4.2
  mkdir -- "${tmp}/dragonfly-vm"
  pushd -- "${tmp}/dragonfly-vm" >/dev/null

  download_and_checksum "dragonfly/${version}-amd64" -o dfly.iso.bz2 \
    "https://mirror-master.dragonflybsd.org/iso-images/dfly-x86_64-${version}_REL.iso.bz2"

  # Rebuild the live CD with a minimal /etc/rc and no loader menu.
  # The stock kernel mounts /dev/cd0 as its root and populates /dev.
  mkdir -p -- root/{dev,etc,root,tmp,mnt,proc,var}
  lbzip2 -dc dfly.iso.bz2 | bsdtar -xf - -C root bin sbin lib libexec \
    etc/{fstab,hosts,group,passwd,pwd.db,spwd.db,services,protocols,login.conf} \
    boot/cdboot boot/loader boot/defaults/loader.conf boot/kernel/kernel \
    boot/kernel/{virtio,virtio_pci,virtio_blk,acpi,tmpfs,cd9660}.ko \
    usr/bin/{tr,uname,env,readlink,stat} usr/libexec/ld-elf.so.2 usr/lib/thread \
    'usr/lib/lib*.so.*' 'usr/lib/gcc80/lib*.so.*'
  # Use the stock dloader's optcd. Its cd command does not accept --.
  cat >root/boot/dloader.rc <<'EOF'
include defaults/loader.conf
optcd kernel
set module_path=";modules"
acpi_load="YES"
console="comconsole"
kernel_options="-Ch"
virtio_load="YES"
virtio_pci_load="YES"
virtio_blk_load="YES"
tmpfs_load="YES"
kern.cam.scsi_delay="100"
loadall
boot
EOF
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/dragonfly.sh" root/etc/rc
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/serve.sh" root/etc/serve.sh
  genisoimage -quiet -r -b boot/cdboot -no-emul-boot -boot-load-size 4 -o "${image_dir}/root.iso" root
  popd >/dev/null
}
install_bsd_runner() {
  case "${runner}" in
    '' | none) return 0 ;;
    qemu-system) ;;
    *) reject_runner_input_option ;;
  esac
  if [[ -n "${INPUT_QEMU}" ]]; then
    bail "specifying the QEMU version is not yet supported for ${target}"
  fi
  local image_dir="${runner_tmp}/${target}-runner" arch qemu_arch
  case "${target}" in
    aarch64-unknown-freebsd | aarch64-unknown-netbsd | aarch64-unknown-openbsd)
      arch=aarch64
      qemu_arch=aarch64
      ;;
    powerpc64-unknown-freebsd | powerpc64le-unknown-freebsd | powerpc64-unknown-openbsd)
      arch="${target%%-*}"
      qemu_arch=ppc64
      ;;
    i686-unknown-freebsd | x86_64-unknown-freebsd | x86_64-unknown-netbsd | x86_64-unknown-openbsd | x86_64-unknown-dragonfly)
      arch=amd64
      qemu_arch=x86_64
      if [[ "${host_arch}" == x86_64 && "${RUNNER_ENVIRONMENT:-}" == github-hosted && -e /dev/kvm && ! -w /dev/kvm ]]; then
        enable_kvm || warn "could not enable KVM, using software emulation"
      fi
      ;;
    *) reject_runner_input_option ;;
  esac
  printf '::group::Install %s runner\n' "${target}"
  # Other BSDs install their dependencies together with LLVM.
  if [[ "${target}" == *-netbsd ]]; then
    add_runner_packages ca-certificates curl tar zstd gzip makefs xz-utils diffutils util-linux
    install_apt_packages
  fi
  mkdir -p -- "${image_dir}/bin"
  install_qemu_system "${image_dir}" "${qemu_arch}"
  case "${target}" in
    *-freebsd) install_freebsd_image "${image_dir}" "${arch}" ;;
    *-netbsd) install_netbsd_image "${image_dir}" "${arch/aarch64/evbarm-aarch64}" ;;
    *-openbsd) install_openbsd_image "${image_dir}" "${arch/aarch64/arm64}" ;;
    *-dragonfly) install_dragonfly_image "${image_dir}" ;;
  esac
  local vm_runner="${image_dir}/bin/${target}-qemu-system-runner"
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/bsd/runner.sh" "${vm_runner}"
  x "${vm_runner}" --prepare
  if [[ "${target}" == powerpc64*-unknown-freebsd ]]; then
    # A restored pSeries VM can report "running" but never read the
    # status disk. Check the snapshot before running any user code.
    printf '#!/bin/sh\nexit 0\n' >"${tmp}/check-restore"
    if ! BSD_REUSE_VM=0 timeout -k 5s 30s "${vm_runner}" "${tmp}/check-restore"; then
      warn 'FreeBSD VM failed to resume, preparing a new snapshot'
      rm -- "${image_dir}/state" "${image_dir}/ram"
      x "${vm_runner}" --prepare
      BSD_REUSE_VM=0 timeout -k 5s 30s "${vm_runner}" "${tmp}/check-restore" || {
        [[ $? == 124 ]] || bail 'FreeBSD VM failed to resume'
        warn 'FreeBSD VM timed out again, booting on demand'
        rm -- "${image_dir}/state" "${image_dir}/ram"
      }
    fi
  fi
  # Cargo splits the runner on whitespace, including spaces in RUNNER_TEMP.
  printf '%s\n' "${image_dir}/bin" >>"${GITHUB_PATH}"
  printf 'CARGO_TARGET_%s_RUNNER=%s-qemu-system-runner\n' "${target_upper}" "${target}" >>"${GITHUB_ENV}"
  printf '::endgroup::\n'
}
install_illumos_runner() {
  case "${runner}" in
    '' | none) return 0 ;;
    qemu-system) ;;
    *) reject_runner_input_option ;;
  esac
  if [[ -n "${INPUT_QEMU}" ]]; then
    bail "specifying the QEMU version is not yet supported for ${target}"
  fi
  local image_dir="${runner_tmp}/${target}-runner" arch="${target%%-*}" url
  printf '::group::Install %s runner\n' "${target}"
  add_runner_packages ca-certificates curl tar zstd gzip diffutils util-linux
  case "${arch}" in
    x86_64)
      if [[ "${host_arch}" == x86_64 && "${RUNNER_ENVIRONMENT:-}" == github-hosted && -e /dev/kvm && ! -w /dev/kvm ]]; then
        enable_kvm || warn "could not enable KVM, using software emulation"
      fi
      ;;
    *) reject_runner_input_option ;;
  esac
  install_apt_packages
  mkdir -p -- "${image_dir}/bin"
  install_qemu_system "${image_dir}" "${arch}"
  pushd -- "${image_dir}" >/dev/null
  case "${arch}" in
    x86_64)
      local miniroot_pid files_pid
      url=https://downloads.omnios.org/media/r151060/omnios-r151060
      (
        download_and_checksum illumos/r151060-miniroot.gz -o miniroot.gz "${url}.miniroot.gz"
        gzip -d -- miniroot.gz
      ) &
      miniroot_pid=$!
      (
        download_and_checksum illumos/r151060-unix -o unix "${url}.unix"
        # The installer lacks libsendfile and liblgrp and only ships dangling
        # links for the GCC runtimes. Use the matching OmniOS IPS packages.
        url=https://pkg.omnios.org/r151060/core/file/1
        download_and_checksum illumos/r151060-libgcc_s.so.1.gz -o libgcc_s.so.1.gz "${url}/b6d3de0d05b8e4d8f3d1a6af008b169e44fc9e56"
        download_and_checksum illumos/r151060-libssp.so.0.gz -o libssp.so.0.gz "${url}/7277ccd8ccd6009a2277befd4752c02f6b0717d1"
        download_and_checksum illumos/r151060-libsendfile.so.1.gz -o libsendfile.so.1.gz "${url}/72b3deef98c8259817572eb5ced09d210aa2bb9f"
        download_and_checksum illumos/r151060-liblgrp.so.1.gz -o liblgrp.so.1.gz "${url}/01e9b44cf5e18b0b7f38edc3a178e34ebeed74dd"
        gzip -d -- lib*.gz
      ) &
      files_pid=$!
      wait_for_downloads "${miniroot_pid}" "${files_pid}"

      # QEMU aligns multiboot modules relative to the kernel load address.
      # Prepend the pinned kernel's header (offset 352) with both its header
      # and load addresses rounded down to 0xbff000. Keep the original ELF
      # at 0xbffea8 so the entry point is unchanged and the ramdisk aligned.
      mkdir -p -- platform/i86pc/kernel/amd64
      {
        dd if=unix bs=1 skip=352 count=12 status=none
        printf '\x00\xf0\xbf\x00\x00\xf0\xbf\x00'
        dd if=unix bs=1 skip=372 count=12 status=none
        head -c $((0xea8 - 32)) /dev/zero
        cat -- unix
      } >platform/i86pc/kernel/amd64/unix

      # Replace the pinned UFS miniroot's /etc/inittab in its contiguous
      # 867-byte fragment. Skip the installer and read init.sh from disk.
      local inittab="${GITHUB_ACTION_PATH}/runner/illumos/inittab" size
      size=$(stat -c %s "${inittab}")
      ((size < 867)) || bail 'illumos inittab does not fit in miniroot'
      {
        cat -- "${inittab}"
        printf '%*s\n' "$((866 - size))" ''
      } | dd of=miniroot bs=1 seek=171883374 conv=notrunc status=none
      ;;
  esac
  popd >/dev/null
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/illumos/init.sh" "${image_dir}/init.sh"
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/illumos/runner.sh" "${image_dir}/bin/${target}-qemu-system-runner"
  x "${image_dir}/bin/${target}-qemu-system-runner" --prepare
  printf '%s\n' "${image_dir}/bin" >>"${GITHUB_PATH}"
  printf 'CARGO_TARGET_%s_RUNNER=%s-qemu-system-runner\n' "${target_upper}" "${target}" >>"${GITHUB_ENV}"
  printf '::endgroup::\n'
}
install_qemu_system_x32() {
  printf '::group::Install %s runner\n' "${target}"
  add_runner_packages ca-certificates curl tar zstd busybox-static cpio util-linux
  install_apt_packages
  if [[ "${host_arch}" == x86_64 && "${RUNNER_ENVIRONMENT:-}" == github-hosted && -e /dev/kvm && ! -w /dev/kvm ]]; then
    enable_kvm || warn "could not enable KVM, using software emulation"
  fi
  local image_dir="${runner_tmp}/${target}-runner"
  mkdir -p -- "${image_dir}/bin"
  local root="${tmp}/root"
  install_qemu_system "${image_dir}" x86_64

  pushd -- "${image_dir}" >/dev/null
  download_and_checksum "x32/linux" \
    -O https://deb.debian.org/debian/dists/trixie/main/installer-amd64/20250803/images/netboot/debian-installer/amd64/linux
  popd >/dev/null

  mkdir -p -- "${root}"/{bin,dev,libx32,proc,tmp}
  chmod 1777 "${root}/tmp"
  install -m 0755 -- "${sysroot_dir}"/lib/*.so.* "${root}/libx32/"
  install -m 0755 -- "$(type -P busybox)" "${root}/bin/busybox"
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/x32/init.sh" "${root}/init"
  pushd -- "${root}" >/dev/null
  find . -print0 | cpio --quiet --null --create --format=newc --owner=0:0 | gzip -1 \
    >"${image_dir}/initrd.gz"
  popd >/dev/null
  install -m 0755 -- "${GITHUB_ACTION_PATH}/runner/x32/runner.sh" "${image_dir}/bin/${target}-qemu-system-runner"
  # Cargo splits the runner on whitespace, including spaces in RUNNER_TEMP.
  printf '%s\n' "${image_dir}/bin" >>"${GITHUB_PATH}"
  printf 'CARGO_TARGET_%s_RUNNER=%s-qemu-system-runner\n' "${target_upper}" "${target}" >>"${GITHUB_ENV}"
  printf '::endgroup::\n'
}
# Refs: https://github.com/qemu/qemu/blob/v10.2.0/scripts/qemu-binfmt-conf.sh
register_binfmt() {
  printf '::group::Register binfmt\n'
  if [[ ! -d /proc/sys/fs/binfmt_misc ]]; then
    sudo /sbin/modprobe binfmt_misc
  fi
  if [[ ! -f /proc/sys/fs/binfmt_misc/register ]]; then
    # TODO: return with failure instead of exit for unprivileged containers
    sudo mount binfmt_misc -t binfmt_misc /proc/sys/fs/binfmt_misc
  fi
  printf '%s\n' "Setting ${runner_path} as binfmt interpreter for ${target}"
  local magic
  local mask
  case "$1" in
    qemu-user)
      case "${qemu_arch}" in
        aarch64)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        aarch64_be)
          magic='\x7fELF\x02\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        aarch64_ilp32)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        alpha)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x26\x90'
          mask='\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        arm)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        armeb)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        cskyv2)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xfc\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        i386)
          # i386
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x03\x00'
          mask='\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          sudo tee -- /proc/sys/fs/binfmt_misc/register >/dev/null \
            <<<":${target}-i386:M::${magic}:${mask}:${runner_path}:F"
          # i486
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x06\x00'
          mask='\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          sudo tee -- /proc/sys/fs/binfmt_misc/register >/dev/null \
            <<<":${target}-i486:M::${magic}:${mask}:${runner_path}:F"
          printf '::endgroup::\n'
          return
          ;;
        hexagon)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xa4\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        hppa)
          magic='\x7f\x45\x4c\x46\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x0f'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        loongarch64)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x02\x01'
          mask='\xff\xff\xff\xff\xff\xff\xff\xfc\x00\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        m68k)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x04'
          mask='\xff\xff\xff\xff\xff\xff\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        mips)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x20'
          ;;
        mipsel)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x20\x00\x00\x00'
          ;;
        mips64)
          magic='\x7fELF\x02\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        mips64el)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        mipsn32)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x20'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x20'
          ;;
        mipsn32el)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x20\x00\x00\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x20\x00\x00\x00'
          ;;
        ppc)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x14'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        ppc64)
          magic='\x7fELF\x02\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x15'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        ppc64le)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x15\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\x00'
          ;;
        riscv32)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xf3\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        riscv64)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xf3\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        s390x)
          magic='\x7fELF\x02\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x16'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        sh4)
          magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x2a\x00'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        sh4eb)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x2a'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        sparc32plus)
          magic='\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x12'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        sparc64)
          magic='\x7fELF\x02\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x2b'
          mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff'
          ;;
        x86_64)
          magic='\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00'
          mask='\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
          ;;
        *) bail "internal error: unrecognized qemu arch '${qemu_arch}'" ;;
      esac
      ;;
    wasmtime)
      magic='\x00asm'
      mask='\xff\xff\xff\xff'
      ;;
    wine)
      magic='MZ'
      mask=''
      ;;
    *) bail "internal error: unrecognized register_binfmt argument '$1'" ;;
  esac
  sudo tee -- /proc/sys/fs/binfmt_misc/register >/dev/null \
    <<<":${target}:M::${magic}:${mask}:${runner_path}:F"
  printf '::endgroup::\n'
}
install_valgrind() {
  # TODO: we should accept <major>.<minor>.
  if [[ ! "${valgrind_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    bail "invalid Valgrind version '${valgrind_version}'; supported format is <major>.<minor>.<patch>"
  fi
  printf '::group::Instal Valgrind\n'
  # TODO: distribute the latest valgrind without docker
  install_docker
  # https://github.com/taiki-e/dockerfiles/pkgs/container/valgrind
  retry docker create --name valgrind "ghcr.io/taiki-e/valgrind:${valgrind_version}-${valgrind_arch}-dist"
  docker cp -- valgrind:/valgrind "${tmp}"/valgrind
  docker rm -f -- valgrind >/dev/null
  sudo cp -R -- "${tmp}"/valgrind/. /usr/
  printf '::endgroup::\n'
}
install_docker() {
  if ! type -P docker >/dev/null; then
    apt_packages+=(docker.io)
    if grep -Eq '^ID=debian$' /etc/os-release; then
      version_id=$(grep -E '^VERSION_ID=' /etc/os-release | cut -d= -f2)
      case "${version_id//\"/}" in
        [0-9] | 1[0-2]) ;;
        *) apt_packages+=(docker-cli) ;;
      esac
    fi
    install_apt_packages
  fi
}

reject_package_input_option() {
  if [[ ${#packages[@]} -gt 0 ]]; then
    if [[ "${RUNNER_OS}" == Linux ]]; then
      bail "'package' input option is not supported yet for ${target}"
    else
      bail "'package' input option is not supported yet on ${RUNNER_OS} host"
    fi
  fi
}
reject_runner_input_option() {
  bail "invalid runner '${runner}' for ${target}"
}

setup_linux_host() {
  apt_packages=()
  dpkg_add_architecture=''
  if [[ "${host}" == "${target}" ]]; then
    # TODO: can we reduce the setup time by providing an option to skip installing packages for C++?
    # TODO: other lang? https://packages.ubuntu.com/search?lang=en&suite=noble&arch=any&searchon=names&keywords=13-aarch64-linux-gnu
    if ! type -P g++ >/dev/null; then
      apt_packages+=(g++)
    fi
    if [[ ${#packages[@]} -gt 0 ]]; then
      for package in "${packages[@]}"; do
        apt_packages+=("${package}")
      done
    fi
  else
    case "${target}" in
      *-linux-gnu*) install_linux_gnu_toolchain ;;
      *-linux-musl*) install_linux_musl_toolchain ;;
      *-linux-uclibc*) install_rust_cross_toolchain ;;
      *-android*) install_android_toolchain ;;
      *-freebsd*) install_freebsd_toolchain ;;
      *-netbsd*) install_netbsd_toolchain ;;
      aarch64-unknown-openbsd | powerpc64-unknown-openbsd | x86_64-unknown-openbsd) install_openbsd_toolchain ;;
      x86_64-unknown-dragonfly) install_dragonfly_toolchain ;;
      *-illumos*) install_illumos_toolchain ;;
      *-fuchsia*) install_fuchsia_toolchain ;;
      *-wasi*) install_wasi_toolchain ;;
      *-windows-gnu*) install_windows_gnu_toolchain ;;
      *) bail "target '${target}' is not supported yet on Linux host" ;;
    esac
  fi
  if [[ -n "${sysroot_dir:-}" ]]; then
    # bindgen's argument parser does not support $'...' used by printf %q.
    local bindgen_sysroot="${sysroot_dir}"
    if [[ "${sysroot_dir}" == *[!a-zA-Z0-9_./-]* ]]; then
      local escaped_quote="'\\''"
      # Older Bash versions keep nested double quotes in the replacement.
      bindgen_sysroot="'${sysroot_dir//\'/${escaped_quote}}'"
    fi
    local bindgen_args="--sysroot=${bindgen_sysroot}"
    case "${target}" in
      *-android* | *-freebsd* | *-openbsd* | *-dragonfly* | *-fuchsia) bindgen_args+=" --target=${cc_target}" ;;
      x86_64-unknown-illumos) bindgen_args+=" --target=x86_64-pc-solaris" ;;
    esac
    printf 'BINDGEN_EXTRA_CLANG_ARGS_%s=%s\n' "${target_lower}" "${bindgen_args}" >>"${GITHUB_ENV}"
  fi

  if [[ -n "${use_qemu_system}" ]]; then
    case "${target}" in
      x86_64-unknown-linux-gnux32) install_qemu_system_x32 ;;
      *) bail "unrecognized target '${target}'" ;;
    esac
  elif [[ -n "${use_qemu_user}" ]]; then
    # https://github.com/taiki-e/rust-cross-toolchain/blob/fcb7a7e6ca14333d93c528f34a1def5a38745b3a/docker/test/entrypoint.sh#L307
    # We usually set QEMU CPU to `max` (or CPU newer than the default if
    # `-cpu=max` is unavailable) to allow testing more CPU features.
    # If you want to test for a specific CPU, you can override it by
    # setting the `QEMU_CPU` environment variable.
    case "${target}" in
      aarch64* | arm64*)
        case "${target}" in
          aarch64_be-*) qemu_arch=aarch64_be ;;
          *ilp32) qemu_arch=aarch64_ilp32 ;;
          *) qemu_arch=aarch64 ;;
        esac
        default_qemu_cpu=max
        ;;
      alpha*)
        qemu_arch=alpha
        ;;
      arm* | thumb*)
        case "${target}" in
          armeb* | thumbeb*) qemu_arch=armeb ;;
          *) qemu_arch=arm ;;
        esac
        default_qemu_cpu=max
        ;;
      csky-*)
        qemu_arch=cskyv2
        case "${target}" in
          *hf) default_qemu_cpu=ck860v ;;
          *) default_qemu_cpu=ck860 ;;
        esac
        ;;
      i?86-*)
        qemu_arch=i386
        ;;
      hppa-*)
        qemu_arch=hppa
        ;;
      hexagon-*)
        qemu_arch=hexagon
        # no -cpu=max
        ;;
      loongarch64-*)
        qemu_arch=loongarch64
        case "${qemu_version}" in
          # -cpu=max has bug around LL.D/SC.D instructions on 11.0+.
          [7-9].* | 10.*) default_qemu_cpu=max ;;
        esac
        ;;
      m68k-*)
        qemu_arch=m68k
        # no -cpu=max
        ;;
      mips-* | mipsel-*)
        qemu_arch="${target%%-*}"
        # no -cpu=max
        ;;
      mips64-* | mips64el-*)
        qemu_arch="${target%%-*}"
        if [[ "${target}" == *'n32' ]]; then
          qemu_arch="${qemu_arch/64/n32}"
        fi
        case "${qemu_version}" in
          # As of QEMU 11.2, only Loongson-3A4000 supports MSA instructions with mips64r5.
          # https://github.com/qemu/qemu/blob/v11.2.0/target/mips/cpu-defs.c.inc
          # In QEMU 11.2+, Loongson-3A4000 requires NaN2008 encoding.
          # https://github.com/qemu/qemu/commit/524732d7df4fd6b4c663b9d4be5a40cdfe17a575
          [7-9].* | 10.* | 11.[0-1]) default_qemu_cpu=Loongson-3A4000 ;;
        esac
        ;;
      mipsisa32r6-* | mipsisa32r6el-*)
        qemu_arch="${target%%-*}"
        qemu_arch="${qemu_arch/isa32r6/}"
        if [[ "${target}" == *'n32' ]]; then
          qemu_arch="${qemu_arch/64/n32}"
        fi
        default_qemu_cpu=mips32r6-generic # no -cpu=max
        ;;
      mipsisa64r6-* | mipsisa64r6el-*)
        qemu_arch="${target%%-*}"
        qemu_arch="${qemu_arch/isa64r6/64}"
        default_qemu_cpu=I6400 # no -cpu=max
        ;;
      powerpc-*spe)
        qemu_arch=ppc
        default_qemu_cpu=e500v2
        ;;
      powerpc-*)
        qemu_arch=ppc
        default_qemu_cpu=Vger # no -cpu=max
        ;;
      powerpc64*)
        qemu_arch="${target%%-*}"
        qemu_arch="${qemu_arch/powerpc/ppc}"
        default_qemu_cpu=power10 # no -cpu=max
        ;;
      riscv32*)
        qemu_arch=riscv32
        default_qemu_cpu=max
        ;;
      riscv64*)
        qemu_arch=riscv64
        default_qemu_cpu=max
        ;;
      s390x*)
        qemu_arch=s390x
        default_qemu_cpu=max
        ;;
      sh4*)
        qemu_arch="${target%%-*}"
        ;;
      sparc-*)
        qemu_arch=sparc32plus
        # no -cpu=max
        ;;
      sparc64-* | sparcv9-*)
        qemu_arch=sparc64
        # no -cpu=max
        ;;
      x86_64*)
        qemu_arch=x86_64
        # qemu does not seem to support emulating x86_64 CPU features on x86_64 hosts.
        # > qemu-x86_64: warning: TCG doesn't support requested feature
        #
        # A way that works well for emulating x86_64 CPU features on x86_64 hosts is to use Intel SDE.
        # https://www.intel.com/content/www/us/en/developer/articles/tool/software-development-emulator.html
        # It is not OSS, but it is licensed under Intel Simplified Software License and redistribution is allowed.
        # https://www.intel.com/content/www/us/en/developer/articles/license/pre-release-license-agreement-for-software-development-emulator.html
        # https://www.intel.com/content/www/us/en/developer/articles/license/onemkl-license-faq.html
        ;;
      *) bail "unrecognized target '${target}'" ;;
    esac
    printf '%s\n' "CARGO_TARGET_${target_upper}_RUNNER=qemu-${qemu_arch}" >>"${GITHUB_ENV}"
    # QEMU's multi-threading support is incomplete and slow.
    printf 'RUST_TEST_THREADS=1\n' >>"${GITHUB_ENV}"
    if [[ -n "${default_qemu_cpu:-}" ]] && [[ -z "${QEMU_CPU:-}" ]]; then
      printf 'QEMU_CPU=%s\n' "${default_qemu_cpu}" >>"${GITHUB_ENV}"
    fi
    case "${target}" in
      *-android*) ;;
      sparc-unknown-linux-gnu)
        if [[ -z "${QEMU_LD_PREFIX:-}" ]]; then
          mkdir -p -- "${runner_tmp}/${target}"
          ln -s -- "${sysroot_dir}/lib32" "${runner_tmp}/${target}/lib"
          printf 'QEMU_LD_PREFIX=%s\n' "${runner_tmp}/${target}" >>"${GITHUB_ENV}"
        fi
        ;;
      *)
        if [[ -n "${sysroot_dir:-}" ]] && [[ -z "${QEMU_LD_PREFIX:-}" ]]; then
          printf 'QEMU_LD_PREFIX=%s\n' "${sysroot_dir}" >>"${GITHUB_ENV}"
        fi
        ;;
    esac
    install_qemu_user
    runner_path="${qemu_bin_dir}/qemu-${qemu_arch}"
    register_binfmt qemu-user
  fi

  valgrind_arch=''
  if [[ -n "${use_valgrind}" ]]; then
    case "${target}" in
      aarch64_be-*) ;;
      aarch64* | arm64*) valgrind_arch=arm64 ;;
      armv7*hf | thumbv7*hf) valgrind_arch=armhf ;;
      i?86-*) valgrind_arch=i386 ;;
      powerpc64le-*) valgrind_arch=ppc64el ;;
      riscv64*) valgrind_arch=riscv64 ;;
      s390x*) valgrind_arch=s390x ;;
      x86_64*) valgrind_arch=amd64 ;;
    esac
    if [[ -z "${use_valgrind}" ]]; then
      bail "valgrind runner is not supported for ${target}"
    fi
    printf '%s\n' "CARGO_TARGET_${target_upper}_RUNNER=valgrind -v --error-exitcode=1 --error-limit=no --leak-check=full --track-origins=yes --fair-sched=yes --gen-suppressions=all" >>"${GITHUB_ENV}"
    printf 'CARGO_PROFILE_RELEASE_DEBUG=true\n' >>"${GITHUB_ENV}"
    export VALGRIND_LIB=/usr/libexec/valgrind
    printf 'VALGRIND_LIB=/usr/libexec/valgrind\n' >>"${GITHUB_ENV}"
    printf 'VALGRIND_INCLUDE=/usr/include\n' >>"${GITHUB_ENV}"
    install_valgrind
  fi

  install_apt_packages

  case "${valgrind_arch}" in
    # Run after install_apt_packages because libc6-dbg is needed.
    arm64 | i386 | amd64) x valgrind --version ;;
  esac
}

# Unknown host arch is allowed for target == host case.
host_arch=''
case "${RUNNER_ARCH}" in
  ARM64) host_arch=aarch64 ;;
  X64) host_arch=x86_64 ;;
esac
case "${RUNNER_OS}" in
  Linux)
    case "${target}" in
      *-linux-gnu*) ;;
      *) reject_package_input_option ;;
    esac
    use_qemu_user=''
    use_qemu_system=''
    use_valgrind=''
    qemu_version="${INPUT_QEMU:-"${default_qemu_version}"}"
    valgrind_version="${INPUT_VALGRIND:-"${default_valgrind_version}"}"
    case "${target}" in
      csky-unknown-linux-gnuabiv2 | csky-unknown-linux-gnuabiv2hf)
        if [[ "${runner}" == 'qemu-user@'* ]] || [[ -n "${INPUT_QEMU}" ]]; then
          bail "specifying the QEMU version is not yet supported for C-SKY"
        fi
        case "${runner}" in
          '' | qemu-user)
            use_qemu_user=1
            qemu_version='9.0'
            ;;
          none) ;;
          *) reject_runner_input_option ;;
        esac
        ;;
      x86_64-unknown-linux-gnux32)
        reject_package_input_option
        if [[ "${host_arch}" != x86_64 ]]; then
          bail "x32 runner is only available on x86_64 Linux"
        fi
        if [[ "${runner}" == 'qemu-system@'* ]] || [[ -n "${INPUT_QEMU}" ]]; then
          bail "specifying the QEMU version is not yet supported for x32"
        fi
        case "${runner}" in
          '' | qemu-system)
            use_qemu_system=1
            qemu_version="${default_qemu_version}"
            ;;
          native | none) ;;
          *) reject_runner_input_option ;;
        esac
        ;;
      riscv64-linux-android)
        [[ "${runner}" == 'none' ]] || bail "no test runner for '${target}', use 'runner: none' for build-only jobs"
        ;;
      *-linux-* | *-android*)
        case "${runner}" in
          '')
            if [[ "${host}" != "${target}" ]]; then
              case "${host_arch}" in
                x86_64)
                  case "${target}" in
                    # On x86 with SSE2, qemu-user is not used by default.
                    x86_64* | i686-*) ;;
                    *) use_qemu_user=1 ;;
                  esac
                  ;;
                aarch64)
                  case "${target}" in
                    aarch64-*) ;;
                    arm* | thumb*)
                      if ! grep -Eq 'CPU.*32-bit' < <(lscpu); then
                        use_qemu_user=1
                      fi
                      ;;
                    *) use_qemu_user=1 ;;
                  esac
                  ;;
                *) bail "unsupported runner.arch '${RUNNER_ARCH}'" ;;
              esac
            fi
            ;;
          native | none) ;;
          qemu-user) use_qemu_user=1 ;;
          qemu-user@*)
            use_qemu_user=1
            qemu_version="${runner#*@}"
            ;;
          valgrind)
            use_valgrind=1
            packages+=(libc6-dbg)
            ;;
          valgrind@*)
            use_valgrind=1
            valgrind_version="${runner#*@}"
            packages+=(libc6-dbg)
            ;;
          *) reject_runner_input_option ;;
        esac
        ;;
      # The installer for each platform checks the runner.
      *-freebsd* | *-netbsd* | *-openbsd* | *-dragonfly*) ;;
      *-illumos) ;;
      *-fuchsia*) ;;
      *-wasi*) ;;
      *-windows-gnu*) ;;
      *) bail "target '${target}' is not supported yet on Linux host" ;;
    esac

    setup_linux_host
    ;;
  # GitHub-provided macOS/Windows runners support cross-compile for other architectures or environments.
  macOS)
    reject_package_input_option
    case "${target}" in
      *-apple-*) ;;
      *) bail "target '${target}' is not supported yet on macOS host" ;;
    esac
    case "${runner}" in
      '' | native | none) ;;
      *) reject_runner_input_option ;;
    esac
    ;;
  Windows)
    reject_package_input_option
    case "${target}" in
      *-windows*) ;;
      *) bail "target '${target}' is not supported yet on Windows host" ;;
    esac
    case "${runner}" in
      '' | native | none) ;;
      *) reject_runner_input_option ;;
    esac
    case "${target}" in
      *-windows*-gnullvm*) install_windows_gnullvm_toolchain ;;
    esac
    ;;
  *) bail "unsupported runner.os '${RUNNER_OS}'" ;;
esac

if [[ -n "${build_std}" ]]; then
  g retry rustup component add rust-src
  printf 'BUILD_STD=-Zbuild-std\n' >>"${GITHUB_ENV}"
else
  if [[ "${target}" != "${host}" ]]; then
    g retry rustup target add "${target}"
  fi
  # Note: -Z doctest-xcompile stabilized in Rust 1.89 wasn't compatible with -Z build-std.
  if [[ "${rustc_version}" =~ nightly|dev ]]; then
    if grep -Eq '\bZ doctest-xcompile\b' < <(cargo -Z help); then
      printf 'DOCTEST_XCOMPILE=-Zdoctest-xcompile\n' >>"${GITHUB_ENV}"
    fi
  fi
fi
printf 'CARGO_BUILD_TARGET=%s\n' "${target}" >>"${GITHUB_ENV}"
