# Changelog

All notable changes to this project will be documented in this file.

This project adheres to [Semantic Versioning](https://semver.org).

<!--
Note: In this file, do not use the hard wrap in the middle of a sentence for compatibility with GitHub comment style markdown rendering.
-->

## [Unreleased]

- Support OpenBSD (build-only)
  - `aarch64-unknown-openbsd`
  - `powerpc64-unknown-openbsd`
  - `x86_64-unknown-openbsd`

  (Other `*-openbsd*` targets supported by [rust-cross-toolchain](https://github.com/taiki-e/rust-cross-toolchain#openbsd) may also work, although this action's CI has not tested them.)

- Support DragonFly BSD (build-only).
  - `x86_64-unknown-dragonfly`

- Support `wasm32-wasip3` on Linux with Wasmtime.

- Use Android NDK r26d on Rust 1.82+ to align [upstream change](https://github.com/rust-lang/rust/pull/120593).

- Update the default FreeBSD version on Rust 1.97+ to 14 to align [upstream change](https://github.com/rust-lang/rust/pull/156607).

- Update the default NetBSD version on Rust 1.99+ to 10 to align [upstream change](https://github.com/rust-lang/rust/pull/158734).

- Android toolchain installation no longer uses docker.

- FreeBSD toolchain installation no longer overrides the default clang.

## [1.46.1] - 2026-12-17

- Fix compatibility issue with `cargo careful` on C-SKY Linux targets.

- Remove `QEMU_CPU=max` for loongarch64 with QEMU 11.2 due to LL.D/SC.D instructions bug.

## [1.46.0] - 2026-12-17

- Support `csky-unknown-linux-gnuabiv2` and `csky-unknown-linux-gnuabiv2hf` on x86_64 Linux.

- Support `x86_64-unknown-linux-gnux32` on x86_64 Linux.

- Update the default QEMU version from 11.1 to 11.2.

- Remove `QEMU_CPU=Loongson-3A4000` for `mips64-*` and `mips64el-*` with QEMU 11.2 because it is no longer compatible with the legacy NaN encoding. This means that the default CPU for these targets with the default NaN encoding no longer supports MSA.

## [1.45.0] - 2026-12-12

- Update the default Valgrind version from 3.28.0 to 3.28.1.

- Update QEMU 11.2 from 11.2.0-rc2 to 11.2.0-rc4.

## [1.44.1] - 2026-12-10

- Work around [GitHub Actions runner issue that `unzip` command sometimes unavailable](https://github.com/actions/runner-images/issues/15504) by using `7z`.

## [1.44.0] - 2026-12-04

- Update the default Valgrind version from 3.27.1 to 3.28.0.

- Fix several QEMU 11.1/11.2 bugs.

## [1.43.1] - 2026-11-23

- Fix several QEMU 11.1/11.2 bugs.

## [1.43.0] - 2026-11-23

- Update the default QEMU version from 11.0 to 11.1.

- setup-cross-toolchain-action no longer uses docker when installing recent versions of QEMU.

## [1.42.0] - 2026-07-19

- Remove `QEMU_CPU=max` for loongarch64 with QEMU 11.0 due to LL.D/SC.D instructions bug.

## [1.41.0] - 2026-05-23

- Update the default Valgrind version from 3.26.0 to 3.27.1.

## [1.40.1] - 2026-05-04

- Revert update of default Valgrind version and default Valgrind arguments change in 1.40.0 due to [Valgrind 3.27.0 bug](https://sourceware.org/git/?p=valgrind.git;a=commit;h=f742af1dff1ce09cb4d9a3dd449201a244886eb3).

## [1.40.0] - 2026-05-03

- Support trailing comma in `package` input option.

- Support specifying Valgrind version via `valgrind` input option and `runner` input option (`valgrind@<version>` syntax).

- Use `--fair-sched=try` instead of `--fair-sched=yes` in default arguments passed to Valgrind.

- Update the default QEMU version from 10.2 to 11.0.

- Update the default Valgrind version from 3.26.0 to 3.27.0.

- Improve robustness for network failure.

## [1.39.2] - 2026-03-29

- Improve support for Ubuntu 26.04.

## [1.39.1] - 2026-03-08

- Avoid triggering [zizmor ref-confusion](https://docs.zizmor.sh/audits/#ref-confusion) when using this action in form of `uses: taiki-e/setup-cross-toolchain-action@v1`.

## [1.39.0] - 2026-03-07

- Support `native` runner for soft-float little-endian Arm linux-gnu targets on GitHub-hosted AArch64 Linux runners (ubuntu-22.04-arm, ubuntu-24.04-arm) with Debian containers.

## [1.38.0] - 2026-01-29

- Support `riscv64a23-unknown-linux-gnu`.

- Fix an [issue when cross-compiling crabgrind](https://github.com/2dav/crabgrind/issues/8).

## [1.37.1] - 2026-01-11

- Enable [release immutability](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases).

## [1.37.0] - 2025-12-30

- Support `{x86_64,aarch64}-pc-windows-gnullvm` on Windows host.

## [1.36.0] - 2025-12-30

- Accept `target: host-tuple` input option (align to [Cargo 1.91+](https://doc.rust-lang.org/nightly/cargo/CHANGELOG.html#cargo-191-2025-10-30)).

## [1.35.0] - 2025-12-29

- Add `runner: valgrind` input option to run tests with Valgrind. ([#35](https://github.com/taiki-e/setup-cross-toolchain-action/issues/35))

- Add `package` input option to install packages for target. ([#34](https://github.com/taiki-e/setup-cross-toolchain-action/issues/34))

  This is currently only supported for some Linux (GNU) targets on Ubuntu/Debian hosts, and packages will be installed using the form: `<sudo as needed> apt-get install --no-install-recommends <each package>:<target's dpkg arch>...`

## [1.34.0] - 2025-12-28

- Set default qemu cpu to `max` on AArch64, Arm, LoongArch64, RISC-V, and s390x.

- Document the QEMU default CPU policy. A similar policy had been in use previously, but now it is being strengthened and formally documented.

  > We usually set QEMU CPU to `max` (or CPU newer than the default if `-cpu=max` is unavailable) to allow testing more CPU features. If you want to test for a specific CPU, you can override it by setting the `QEMU_CPU` environment variable.

## [1.33.0] - 2025-12-28

- Update the default QEMU version from 10.1 to 10.2.

## [1.32.1] - 2025-09-14

- Performance Improvements.

## [1.32.0] - 2025-09-13

- Add `runner: none` input option for all targets to skip installation of runner. ([#28](https://github.com/taiki-e/setup-cross-toolchain-action/issues/28))

## [1.31.1] - 2025-08-29

- Improve support for Debian 13+.

## [1.31.0] - 2025-08-28

- Update the default QEMU version from 10.0 to 10.1.

## [1.30.0] - 2025-08-10

- Update the default QEMU version from 9.2 to 10.0.

- Update documentation to reflect that doctest is now cross-tested by default in Rust 1.89.

## [1.29.1] - 2025-04-12

- Set `PKG_CONFIG_SYSROOT_DIR` instead of `PKG_CONFIG_SYSROOT` which is not actually referred.

## [1.29.0] - 2025-04-10

- Set `PKG_CONFIG_SYSROOT` for most linux-gnu targets. ([#27](https://github.com/taiki-e/setup-cross-toolchain-action/pull/27), thanks @AsherJingkongChen)

## [1.28.3] - 2025-02-20

- Revert the change in 1.28.2 as [it was found to be ineffective in practice](https://github.com/taiki-e/upload-rust-binary-action/issues/94#issuecomment-2669416110).

## [1.28.2] - 2025-02-19

- Work around [configure script issue on `riscv64gc-unknown-linux-musl`](https://github.com/taiki-e/upload-rust-binary-action/issues/94#issuecomment-2666590422). ([9547f73](https://github.com/taiki-e/setup-cross-toolchain-action/commit/9547f7321b5533797e04789a9fb6602c2554e8ce))

## [1.28.1] - 2025-02-08

- Revert the default FreeBSD version update for rustc 1.86 (the current nightly) or later to reflect the [revert in upstream](https://github.com/rust-lang/rust/pull/136582).

## [1.28.0] - 2025-01-22

- Support aarch64/armv7hf linux-musl targets on [new GitHub-hosted AArch64 Linux runners (ubuntu-22.04-arm, ubuntu-24.04-arm)](https://github.blog/changelog/2025-01-16-linux-arm64-hosted-runners-now-available-for-free-in-public-repositories-public-preview/). ([21613a6](https://github.com/taiki-e/setup-cross-toolchain-action/commit/21613a635baac2d556ebddacf9526c8ce529b838))

  The following targets are supported and tested for native execution:

  - aarch64-unknown-linux-musl
  - armv7-unknown-linux-musleabihf

  Other targets may also be work on GitHub-hosted AArch64 Linux runners using QEMU or other runner, but have not yet been tested and support is not guaranteed.

- Update the default Wine version from 9.0 to 10.0. ([5d22667](https://github.com/taiki-e/setup-cross-toolchain-action/commit/5d22667db85c74ea38f07ad797f44a9965ea4af1))

- Update the default OS version to match upstream on [FreeBSD with rustc 1.86+](https://github.com/rust-lang/rust/pull/132232) and [NetBSD with rustc 1.67+](https://github.com/rust-lang/rust/pull/103709)). ([5de3cd0](https://github.com/taiki-e/setup-cross-toolchain-action/commit/5de3cd06a68e58b76ecf33a7cdb02f354aa9177e))

## [1.27.0] - 2025-01-18

- Support aarch64/armv7hf linux-gnu targets on [new GitHub-hosted AArch64 Linux runners (ubuntu-22.04-arm, ubuntu-24.04-arm)](https://github.blog/changelog/2025-01-16-linux-arm64-hosted-runners-now-available-for-free-in-public-repositories-public-preview/). ([#25](https://github.com/taiki-e/setup-cross-toolchain-action/pull/25))

  The following targets are supported and tested for native execution:

  - aarch64-unknown-linux-gnu
  - armv7-unknown-linux-gnueabihf
  - thumbv7neon-unknown-linux-gnueabihf

  Other targets may also be work on GitHub-hosted AArch64 Linux runners using QEMU or other runner, but have not yet been tested and support is not guaranteed.

- Allow cross-compile to arbitrary Apple targets from macOS. ([#25](https://github.com/taiki-e/setup-cross-toolchain-action/pull/25))

  GitHub-provided macOS runners support cross-compile for other targets, so this action just runs `rustup target add` and/or sets some environment variables.

## [1.26.0] - 2024-12-25

- Support windows-gnu/windows-gnullvm targets on ubuntu-24.04.

## [1.25.0] - 2024-12-25

- Document that the following targets are also supported.

  - wasm32-wasip1-threads (on Linux)
  - wasm32-wasip2 (on Linux)

- Update the default QEMU version from 9.1 to 9.2.

## [1.24.0] - 2024-09-07

- Support Mac Catalyst targets on macOS host.

  - aarch64-apple-ios-macabi
  - x86_64-apple-ios-macabi

  GitHub-provided macOS runners support cross-compile for other targets, so this action just runs `rustup target add` and/or sets some environment variables.

- Update the default QEMU version from 9.0 to 9.1.

## [1.23.2] - 2024-08-23

- Work around qemu-armeb 9.0 bug.

## [1.23.1] - 2024-08-11

- Fix build issue with 32-bit android targets on recent nightly due to [upstream change](https://github.com/rust-lang/rust/pull/120593). ([2068a2d](https://github.com/taiki-e/setup-cross-toolchain-action/commit/2068a2dd8a68fdcf653e4fa1312cbe24475ff07b))

## [1.23.0] - 2024-07-12

- Support x86_64-unknown-illumos (build-only). ([#22](https://github.com/taiki-e/setup-cross-toolchain-action/pull/22), thanks @zeeshanlakhani)

- Update the default QEMU version from 8.2 to 9.0.

## [1.22.0] - 2024-06-01

- Partially support `/system/bin/sh` on Android.

## [1.21.1] - 2024-05-03

- Document support status for ubuntu-24.04.

## [1.21.0] - 2024-04-13

- Support containers.

  Note:
  - Only Ubuntu and Debian containers are currently supported.
  - Not fully supported for some targets.
  - `--privileged` option is currently required (due to binfmt).

    ```yaml
    container:
      image: '...'
      options: --privileged
    ```

- Improve robustness of installation.

## [1.20.0] - 2024-01-25

- Update the default Wine version from 8.0 to 9.0.

## [1.19.0] - 2024-01-25

- Update the default QEMU version from 8.1 to 8.2.

## [1.18.0] - 2023-09-22

- Support i686-pc-windows-gnullvm.
- Support sparc-unknown-linux-gnu (experimental).

## [1.17.0] - 2023-08-24

- Update the default QEMU version from 8.0 to 8.1.

## [1.16.0] - 2023-08-11

- Support specifying the QEMU version by using `qemu` input option, or `@` syntax in `runner` input option (if both are set, the latter is preferred).

  For example:

  ```yaml
  - uses: taiki-e/setup-cross-toolchain-action@v1
    with:
      target: aarch64-unknown-linux-gnu
      qemu: '7.2'
  ```

  ```yaml
  - uses: taiki-e/setup-cross-toolchain-action@v1
    with:
      target: aarch64-unknown-linux-gnu
      runner: qemu-user@8.1
  ```

- Support specifying the Wine version by using `wine` input option. Previously only `@` syntax in `runner` input option was supported.

- Update the default Wine version to 8.0.0, which is the latest stable version.

## [1.15.0] - 2023-08-02

- Support windows-gnullvm targets on Linux host.

  - aarch64-pc-windows-gnullvm
  - x86_64-pc-windows-gnullvm

  Running tests is supported on both targets.

## [1.14.0] - 2023-07-28

- Support Windows targets on Windows host.

  - aarch64-pc-windows-msvc (build-only)
  - i586-pc-windows-msvc
  - i686-pc-windows-msvc
  - x86_64-pc-windows-msvc
  - x86_64-pc-windows-gnu

  GitHub-provided Windows runners support cross-compile for other architectures or environments, so this action just runs `rustup target add` and/or sets some environment variables.

  (Other Windows targets may also work, although this action's CI has not tested them.)

## [1.13.0] - 2023-07-28

- Support running WASI and Windows binaries directly on Linux host (via binfmt).

- Support Android targets. ([#13](https://github.com/taiki-e/setup-cross-toolchain-action/pull/13))

  All builtin Android targets are now supported:

  - aarch64-linux-android
  - arm-linux-androideabi
  - armv7-linux-androideabi
  - i686-linux-android
  - thumbv7neon-linux-androideabi
  - x86_64-linux-android

- Support linux-uclibc targets. ([#13](https://github.com/taiki-e/setup-cross-toolchain-action/pull/13))

  All builtin linux-uclibc targets are now supported:

  - armv5te-unknown-linux-uclibceabi
  - armv7-unknown-linux-uclibceabi
  - armv7-unknown-linux-uclibceabihf
  - mips-unknown-linux-uclibc
  - mipsel-unknown-linux-uclibc

- Set `BINDGEN_EXTRA_CLANG_ARGS_<target>` environment variable.

## [1.12.1] - 2023-07-28

- Work around LLVM installation failure. ([#15](https://github.com/taiki-e/setup-cross-toolchain-action/issues/15))

## [1.12.0] - 2023-07-25

- Support loongarch64-unknown-linux-gnu (experimental).

- Performance Improvements.

## [1.11.2] - 2023-07-18

- This action no longer sets `PKG_CONFIG_ALLOW_CROSS=1` environment variable. This was added in 1.10.0, but introduced a regression.

## [1.11.1] - 2023-07-11

- Only set `PKG_CONFIG_ALLOW_CROSS=1` environment variable when `PKG_CONFIG_PATH` environment variable is set by this action or users. This fixes a regression introduced in 1.10.0.

## [1.11.0] - 2023-07-11

- Support macOS targets on macOS host.

  - aarch64-apple-darwin (build-only)
  - x86_64-apple-darwin
  - x86_64h-apple-darwin (build-only due to the CPU of GitHub-provided macOS runners is older than haswell. If you use a large runner, you may be able to run the test.)

  GitHub-provided macOS runners support cross-compile for other architectures or environments, so this action just runs `rustup target add` and/or sets some environment variables.

  (Other macOS targets may also work, although this action's CI has not tested them.)

- Set `PKG_CONFIG_PATH` for most linux-gnu targets.

- This action no longer sets `PKG_CONFIG_ALLOW_CROSS=1` environment variable if `PKG_CONFIG_ALLOW_CROSS` environment variable is already set.

## [1.10.0] - 2023-07-10

- Support linux-musl targets. ([#12](https://github.com/taiki-e/setup-cross-toolchain-action/pull/12))

  All tier 1 or 2 linux-musl targets are now supported:

  - aarch64-unknown-linux-musl
  - arm-unknown-linux-musleabi
  - arm-unknown-linux-musleabihf
  - armv5te-unknown-linux-musleabi
  - armv7-unknown-linux-musleabi
  - armv7-unknown-linux-musleabihf
  - i586-unknown-linux-musl
  - i686-unknown-linux-musl
  - mips-unknown-linux-musl
  - mips64-unknown-linux-muslabi64
  - mips64el-unknown-linux-muslabi64
  - mipsel-unknown-linux-musl
  - x86_64-unknown-linux-musl

  (Other linux-musl targets supported by [rust-cross-toolchain](https://github.com/taiki-e/rust-cross-toolchain#linux-musl) may also work, although this action's CI has not tested them.)

- Add [document about cross-compilation of tier 3 targets](https://github.com/taiki-e/setup-cross-toolchain-action#example-workflow-tier-3-targets).

- Set `PKG_CONFIG_ALLOW_CROSS=1` environment variable when the target triple and host triple is different.

## [1.9.0] - 2023-07-09

- Support more targets:
  - Linux (GNU)
    - armeb-unknown-linux-gnueabi
  - FreeBSD
    - aarch64-unknown-freebsd (build-only)
  - NetBSD
    - aarch64-unknown-netbsd (build-only)
    - x86_64-unknown-netbsd (build-only)

- Support specifying OS version for FreeBSD/NetBSD.

  ```yaml
  - uses: taiki-e/setup-cross-toolchain-action@v1
    with:
      target: x86_64-unknown-freebsd@13
  ```

  ```yaml
  - uses: taiki-e/setup-cross-toolchain-action@v1
    with:
      target: x86_64-unknown-netbsd@9
  ```

- Set `RUST_TEST_THREADS=1` environment variable when QEMU is used as a runner.

  QEMU's multi-threading support is incomplete and slow.

## [1.8.0] - 2023-05-30

- setup-cross-toolchain-action now sets `RANLIB_<target>` environment variable.

- Diagnostic improvements.

## [1.7.0] - 2023-03-12

- setup-cross-toolchain-action no longer sets QEMU_CPU for 32-bit Arm targets by default.

  It was causing problems when running tests that create many threads.

## [1.6.2] - 2023-03-12

- Fix linker error for wasm32-wasi on Rust 1.68.0. This was due to rustc regression and has been [fixed](https://github.com/rust-lang/rust/pull/109156) in 1.68.1.

- Switch to composite action.

## [1.6.1] - 2022-12-13

- Improve robustness for temporary network failures.

## [1.6.0] - 2022-12-04

- Support x86_64-unknown-freebsd and i686-unknown-freebsd. (build-only)

- Fix bug in handling of `runner` input option.

## [1.5.0] - 2022-12-02

- Support wasm32-wasi.

## [1.4.1] - 2022-11-30

- Improve support for C/C++ dependencies on windows-gnu targets.

## [1.4.0] - 2022-11-30

- Support x86_64-pc-windows-gnu on Linux host.

## [1.3.0] - 2022-07-10

- Support aarch64_be-unknown-linux-gnu, riscv32gc-unknown-linux-gnu, mipsisa32r6-unknown-linux-gnu, and mipsisa64r6-unknown-linux-gnuabi64.

- Document support status for ubuntu-22.04.

## [1.2.0] - 2022-02-23

- Change default runner of i586 to qemu-user. ([#5](https://github.com/taiki-e/setup-cross-toolchain-action/pull/5))

## [1.1.1] - 2022-02-23

- Fix the `DOCTEST_XCOMPILE` environment variable.

## [1.1.0] - 2022-02-22

- Support binfmt. This allows running the cross-compiled binaries directly. ([#3](https://github.com/taiki-e/setup-cross-toolchain-action/pull/3))

- Set the `DOCTEST_XCOMPILE` environment variable to easily run cross-testing of doctest. ([#3](https://github.com/taiki-e/setup-cross-toolchain-action/pull/3))

- Add `runner` input option. ([#3](https://github.com/taiki-e/setup-cross-toolchain-action/pull/3))

## [1.0.0] - 2022-02-20

Initial release

[Unreleased]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.46.1...HEAD
[1.46.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.46.0...v1.46.1
[1.46.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.45.0...v1.46.0
[1.45.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.44.1...v1.45.0
[1.44.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.44.0...v1.44.1
[1.44.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.43.1...v1.44.0
[1.43.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.43.0...v1.43.1
[1.43.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.42.0...v1.43.0
[1.42.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.41.0...v1.42.0
[1.41.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.40.1...v1.41.0
[1.40.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.40.0...v1.40.1
[1.40.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.39.2...v1.40.0
[1.39.2]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.39.1...v1.39.2
[1.39.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.39.0...v1.39.1
[1.39.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.38.0...v1.39.0
[1.38.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.37.1...v1.38.0
[1.37.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.37.0...v1.37.1
[1.37.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.36.0...v1.37.0
[1.36.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.35.0...v1.36.0
[1.35.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.34.0...v1.35.0
[1.34.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.33.0...v1.34.0
[1.33.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.32.1...v1.33.0
[1.32.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.32.0...v1.32.1
[1.32.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.31.1...v1.32.0
[1.31.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.31.0...v1.31.1
[1.31.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.30.0...v1.31.0
[1.30.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.29.1...v1.30.0
[1.29.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.29.0...v1.29.1
[1.29.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.28.3...v1.29.0
[1.28.3]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.28.2...v1.28.3
[1.28.2]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.28.1...v1.28.2
[1.28.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.28.0...v1.28.1
[1.28.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.27.0...v1.28.0
[1.27.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.26.0...v1.27.0
[1.26.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.25.0...v1.26.0
[1.25.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.24.0...v1.25.0
[1.24.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.23.2...v1.24.0
[1.23.2]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.23.1...v1.23.2
[1.23.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.23.0...v1.23.1
[1.23.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.22.0...v1.23.0
[1.22.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.21.1...v1.22.0
[1.21.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.21.0...v1.21.1
[1.21.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.20.0...v1.21.0
[1.20.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.19.0...v1.20.0
[1.19.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.18.0...v1.19.0
[1.18.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.17.0...v1.18.0
[1.17.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.16.0...v1.17.0
[1.16.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.15.0...v1.16.0
[1.15.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.14.0...v1.15.0
[1.14.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.13.0...v1.14.0
[1.13.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.12.1...v1.13.0
[1.12.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.12.0...v1.12.1
[1.12.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.11.2...v1.12.0
[1.11.2]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.11.1...v1.11.2
[1.11.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.11.0...v1.11.1
[1.11.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.10.0...v1.11.0
[1.10.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.9.0...v1.10.0
[1.9.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.7.0...v1.8.0
[1.7.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.6.2...v1.7.0
[1.6.2]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.6.1...v1.6.2
[1.6.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.6.0...v1.6.1
[1.6.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.4.1...v1.5.0
[1.4.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/taiki-e/setup-cross-toolchain-action/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/taiki-e/setup-cross-toolchain-action/releases/tag/v1.0.0
