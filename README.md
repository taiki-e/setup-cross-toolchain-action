# setup-cross-toolchain-action

[![release](https://img.shields.io/github/release/taiki-e/setup-cross-toolchain-action?style=flat-square&logo=github)](https://github.com/taiki-e/setup-cross-toolchain-action/releases/latest)
[![github actions](https://img.shields.io/github/actions/workflow/status/taiki-e/setup-cross-toolchain-action/ci.yml?branch=main&style=flat-square&logo=github)](https://github.com/taiki-e/setup-cross-toolchain-action/actions)

GitHub Action for setup toolchains for cross compilation and cross testing for Rust.

- [Usage](#usage)
  - [Inputs](#inputs)
  - [Example workflow: Basic usage](#example-workflow-basic-usage)
  - [Example workflow: Multiple targets](#example-workflow-multiple-targets)
  - [Example workflow: Doctest](#example-workflow-doctest)
  - [Example workflow: Tier 3 targets](#example-workflow-tier-3-targets)
- [Platform Support](#platform-support)
  - [Linux (GNU)](#linux-gnu)
  - [Linux (musl)](#linux-musl)
  - [Linux (uClibc)](#linux-uclibc)
  - [Android](#android)
  - [FreeBSD](#freebsd)
  - [NetBSD](#netbsd)
  - [OpenBSD](#openbsd)
  - [DragonFly BSD](#dragonfly-bsd)
  - [illumos](#illumos)
  - [Fuchsia](#fuchsia)
  - [WASI](#wasi)
  - [Windows (MinGW)](#windows-mingw)
  - [Windows (LLVM MinGW)](#windows-llvm-mingw)
  - [Windows (MSVC)](#windows-msvc)
  - [macOS](#macos)
  - [Mac Catalyst](#mac-catalyst)
  - [Requirements of "Supported targets"](#requirements-of-supported-targets)
- [Security](#security)
- [Compatibility](#compatibility)
- [Related Projects](#related-projects)
- [License](#license)

## Usage

### Inputs

| Name | Required | Description | Type | Default |
| ---- | :------: | ----------- | ---- | ------- |
| target | **✓** | Target triple | String | |
| runner | | Test runner (`none` or platform specific runner described in [Platform Support](#platform-support) section) | String | |
| package | | Packages to install for target (whitespace or comma separated list) \[1] | String | |

\[1]: This is currently only supported for some Linux (GNU) targets on Ubuntu/Debian hosts, and packages will be installed using the form: `<sudo as needed> apt-get install --no-install-recommends <each package>:<target's dpkg arch>...`

### Example workflow: Basic usage

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Install Rust
        run: rustup update stable
      - name: Install cross-compilation tools
        uses: taiki-e/setup-cross-toolchain-action@v1
        with:
          target: aarch64-unknown-linux-gnu
      # setup-cross-toolchain-action sets the `CARGO_BUILD_TARGET` environment variable,
      # so there is no need for an explicit `--target` flag.
      - run: cargo test --verbose
      # `cargo run` also works.
      - run: cargo run --verbose
      # You can also run the cross-compiled binaries directly (via binfmt).
      - run: ./target/aarch64-unknown-linux-gnu/debug/my-app
```

### Example workflow: Multiple targets

```yaml
jobs:
  test:
    strategy:
      matrix:
        target:
          - aarch64-unknown-linux-gnu
          - riscv64gc-unknown-linux-gnu
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Install Rust
        run: rustup update stable
      - name: Install cross-compilation tools
        uses: taiki-e/setup-cross-toolchain-action@v1
        with:
          target: ${{ matrix.target }}
      - run: cargo test --verbose
```

### Example workflow: Doctest

Since Rust 1.89, doctest is cross-tested by default.

<details><summary>For old Rust versions.</summary>

For old Rust versions, cross-testing of doctest is available only on nightly.
If you want to use new, old stable, and old nightly in the same matrix, you can use the `DOCTEST_XCOMPILE` environment variable set by this action to enable doctest only in Rust 1.89+ and old nightly.

```yaml
jobs:
  test:
    strategy:
      matrix:
        rust:
          - stable
          - nightly
        target:
          - aarch64-unknown-linux-gnu
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Install Rust
        run: rustup update ${{ matrix.rust }} && rustup default ${{ matrix.rust }}
      - name: Install cross-compilation tools
        uses: taiki-e/setup-cross-toolchain-action@v1
        with:
          target: ${{ matrix.target }}
      # On old nightly and `-Z doctest-xcompile` is available,
      # `$DOCTEST_XCOMPILE` is `-Zdoctest-xcompile`.
      #
      # On stable, and nightly since Rust 1.89, `$DOCTEST_XCOMPILE` is not set.
      - run: cargo test --verbose $DOCTEST_XCOMPILE
```

</details>

### Example workflow: Tier 3 targets

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Install Rust
        run: rustup update nightly && rustup default nightly
      - name: Install cross-compilation tools
        uses: taiki-e/setup-cross-toolchain-action@v1
        with:
          target: aarch64_be-unknown-linux-gnu
      - run: cargo test --verbose -Z build-std
```

Cross-compilation of tier 3 targets currently requires nightly to build std.
If you want to use tier 1/2 and tier 3 in the same matrix, you can use the `BUILD_STD` environment variable set by this action to use `-Z build-std` only for tier 3 targets.

```yaml
jobs:
  test:
    strategy:
      matrix:
        target:
          - aarch64-unknown-linux-gnu
          - aarch64_be-unknown-linux-gnu
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Install Rust
        run: rustup update nightly && rustup default nightly
      - name: Install cross-compilation tools
        uses: taiki-e/setup-cross-toolchain-action@v1
        with:
          target: ${{ matrix.target }}
      # If target is tier 3, `$BUILD_STD` is `-Zbuild-std`.
      # Otherwise, `$BUILD_STD` is not set.
      #
      # Once `Z build-std` is stabilized, the corresponding flag
      # will be set to `$BUILD_STD` (if it is available).
      - run: cargo test --verbose $BUILD_STD
```

## Platform Support

### Linux (GNU)

| C++ | test |
| --- | ---- |
| ✓ (libstdc++) \[1] | ✓ |

\[1]: Except for loongarch64-unknown-linux-gnu

**Supported targets:**

| target | host | runner | note |
| ------ | ---- | ------ | ---- |
| [`aarch64-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/aarch64-unknown-linux-gnu.html) | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | native (default, aarch64 host only), qemu-user, valgrind (aarch64 host only) | |
| `aarch64_be-unknown-linux-gnu` | Ubuntu (18.04,        22.04, 24.04, 26.04), Debian (10-13) \[2] | qemu-user | tier3 |
| `arm-unknown-linux-gnueabi` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user, native (aarch64 Debian host only) | |
| [`armeb-unknown-linux-gnueabi`](https://doc.rust-lang.org/rustc/platform-support/armeb-unknown-linux-gnueabi.html) | Ubuntu (18.04,        22.04), Debian (10-13) \[3] | qemu-user | tier3 |
| `armv5te-unknown-linux-gnueabi` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user, native (aarch64 Debian host only) | |
| [`armv7-unknown-linux-gnueabi`](https://doc.rust-lang.org/rustc/platform-support/armv7-unknown-linux-gnueabi.html) | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user, native (aarch64 Debian host only) | |
| [`armv7-unknown-linux-gnueabihf`](https://doc.rust-lang.org/rustc/platform-support/armv7-unknown-linux-gnueabi.html) | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | native (default, aarch64 host only), qemu-user, valgrind (aarch64 host only) | |
| [`csky-unknown-linux-gnuabiv2`](https://doc.rust-lang.org/rustc/platform-support/csky-unknown-linux-gnuabiv2.html) | x86_64 Ubuntu (22.04, 24.04, 26.04) | qemu-user | tier3, experimental |
| [`csky-unknown-linux-gnuabiv2hf`](https://doc.rust-lang.org/rustc/platform-support/csky-unknown-linux-gnuabiv2.html) | x86_64 Ubuntu (22.04, 24.04, 26.04) | qemu-user | tier3, experimental |
| `i586-unknown-linux-gnu` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04) \[1] | native (x86_64 host only), qemu-user (default) | \[6], [Demotion to tier 3 is proposed](https://github.com/rust-lang/compiler-team/issues/1054) |
| `i686-unknown-linux-gnu` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04) \[1] | native (default, x86_64 host only), qemu-user, valgrind (x86_64 host only) | \[6] |
| [`loongarch64-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/loongarch-linux.html) | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[4] | qemu-user | experimental |
| `mips-unknown-linux-gnu` | Ubuntu (18.04,        22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 |
| `mips64-unknown-linux-gnuabi64` | Ubuntu (18.04,        22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 |
| `mips64el-unknown-linux-gnuabi64` | Ubuntu (18.04, 20.04, 22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 |
| [`mipsel-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/mipsel-unknown-linux-gnu.html) | Ubuntu (18.04, 20.04, 22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 |
| [`mipsisa32r6-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/mips-release-6.html) | Ubuntu               (22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 \[7] |
| [`mipsisa32r6el-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/mips-release-6.html) | Ubuntu        (20.04, 22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 \[7] |
| [`mipsisa64r6-unknown-linux-gnuabi64`](https://doc.rust-lang.org/rustc/platform-support/mips-release-6.html) | Ubuntu               (22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 |
| [`mipsisa64r6el-unknown-linux-gnuabi64`](https://doc.rust-lang.org/rustc/platform-support/mips-release-6.html) | Ubuntu        (20.04, 22.04, 24.04), Debian (10-13) \[1] | qemu-user | tier3 |
| `powerpc-unknown-linux-gnu` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| `powerpc64-unknown-linux-gnu` | Ubuntu (18.04,        22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| [`powerpc64le-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/powerpc64le-unknown-linux-gnu.html) | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| `riscv32gc-unknown-linux-gnu` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[5] | qemu-user | |
| [`riscv64a23-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/riscv64a23-unknown-linux-gnu.html) | ubuntu (18.04,        22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| [`riscv64gc-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/riscv64gc-unknown-linux-gnu.html) | ubuntu (18.04,        22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| [`s390x-unknown-linux-gnu`](https://doc.rust-lang.org/rustc/platform-support/s390x-unknown-linux-gnu.html) | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| `sparc-unknown-linux-gnu` | Ubuntu (18.04,        22.04, 24.04, 26.04), Debian (10, 12, 13) \[1] | qemu-user | tier3, experimental |
| `sparc64-unknown-linux-gnu` | Ubuntu (18.04,        22.04, 24.04, 26.04), Debian (10-13) \[1] | qemu-user | |
| `thumbv7neon-unknown-linux-gnueabihf` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | native (default, aarch64 host only), qemu-user | |
| `x86_64-unknown-linux-gnu` | Ubuntu (18.04, 20.04, 22.04, 24.04, 26.04), Debian (10-13) \[1] | native (default, x86_64 host only), qemu-user, valgrind (x86_64 host only) | |
| `x86_64-unknown-linux-gnux32` | x86_64 Ubuntu (22.04, 24.04, 26.04) \[1] | [qemu-system](#qemu-system-runner) (default), native (requires kernel support) | experimental |

\[1]: [GCC 15](https://packages.ubuntu.com/en/resolute/gcc), [glibc 2.43](https://packages.ubuntu.com/en/resolute/libc6-dev) on Ubuntu 26.04. [GCC 13](https://packages.ubuntu.com/en/noble/gcc), [glibc 2.39](https://packages.ubuntu.com/en/noble/libc6-dev) on Ubuntu 24.04. [GCC 11](https://packages.ubuntu.com/en/jammy/gcc), [glibc 2.35](https://packages.ubuntu.com/en/jammy/libc6-dev) on Ubuntu 22.04. GCC 9, glibc 2.31 on Ubuntu 20.04. GCC 7, glibc 2.27 on Ubuntu 18.04. [GCC 14](https://packages.debian.org/en/trixie/gcc), [glibc 2.41](https://packages.debian.org/en/trixie/libc6-dev) on Debian 13. [GCC 12](https://packages.debian.org/en/bookworm/gcc), [glibc 2.36](https://packages.debian.org/en/bookworm/libc6-dev) on Debian 12. [GCC 10](https://packages.debian.org/en/bullseye/gcc), [glibc 2.31](https://packages.debian.org/en/bullseye/libc6-dev) on Debian 11. [GCC 8](https://packages.debian.org/en/buster/gcc), [glibc 2.28](https://packages.debian.org/en/buster/libc6-dev) on Debian 10.<br>
\[2]: GCC 14, glibc 2.40<br>
\[3]: GCC 7, glibc 2.25<br>
\[4]: GCC 14, glibc 2.40<br>
\[5]: GCC 11, glibc 2.33<br>
\[6]: Not fully supported with containers.<br>
\[7]: `CARGO_PROFILE_DEV_OPT_LEVEL=1` or other non-zero opt-level is needed to work around LLVM 22-23 bug.

<!-- omit in toc -->
#### <a name="qemu-user-runner"></a>qemu-user runner

The current default QEMU version is 11.2 except for C-SKY.

For C-SKY, specifying the QEMU version is not yet supported, and this action passes `-no-pie` to GCC because position-independent executables built with this toolchain crash under QEMU. Use `runner: none` to build without this workaround.

This runner sets `RUST_TEST_THREADS=1` because QEMU's multi-threading support is incomplete and slow.

We usually set QEMU CPU to `max` (or CPU newer than the default if `-cpu=max` is unavailable) to allow testing more CPU features. If you want to test for a specific CPU, you can override it by setting the `QEMU_CPU` environment variable.

You can select/pin the version by using `qemu` input option, or `@` syntax in `runner` input option (if both are set, the latter is preferred). For example:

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
    runner: qemu-user@11.2
```

Available QEMU versions: 7.2 - 11.2

<!-- omit in toc -->
#### <a name="qemu-system-runner"></a>qemu-system runner

**Note:** binfmt does not work with this runner.

With this runner, `cargo run` and `cargo test` use system-mode QEMU. The x32 runner boots a minimal Linux guest on first use. Most BSD and illumos guests boot during setup. The runner restores a separate VM for each executable unless reuse is enabled. OpenBSD on powerpc64 boots a single-CPU VM on first use because QEMU cannot restore the PowerNV guest. On powerpc64 and powerpc64le, FreeBSD boots on demand if the replacement snapshot also times out during setup. On x86_64 hosts, x86 guests use KVM when available.

On GitHub-hosted runners, FreeBSD, NetBSD, OpenBSD, DragonFly BSD and illumos reuse the VM within a job by default when QEMU uses software emulation (TCG). Executables run one at a time and share the guest kernel and network stack. The runner pauses the VM between executables. It discards the VM on failure or if it detects leftover processes or changes to the hostname, network interfaces or terminal settings.

- BSD guests check for changes to mount options and permissions on common devices. They also check writable directories (`/tmp` and, on FreeBSD, `/root` and `/var`) for leftover files and changes to permissions or file flags. On NetBSD, the runner remounts `/dev` read-only.
- Reused illumos guests have a read-only root, the installer's device links and a new `/tmp` for each executable. The runner also checks the mount table, `/etc/svc/volatile` and permissions on common devices for changes. Set `ILLUMOS_REUSE_VM=0` during setup to prepare a writable root and run `devfsadm` once for the entire job.

Set `BSD_REUSE_VM=0` or `ILLUMOS_REUSE_VM=0` on test steps that change system-wide settings such as routing tables, need independent VMs or must run concurrently. BSD and illumos guests using KVM or running on self-hosted runners always use separate VMs.

On [Fuchsia](#fuchsia) and OpenBSD on powerpc64, running hundreds of separate doctest executables can be slow. Rust 2024 merges compatible doctests by default. On nightly, crates using earlier editions can try adding `-Z unstable-options --merge-doctests=yes` to `RUSTDOCFLAGS`. This requires mergeable tests and the target's `libtest` (use `-Zbuild-std=std,test` when building the standard library for a doctest-only run). Merged doctests run in the same process in these guests because the runner does not forward the host executable path.

The guest receives the executable and its arguments. The x32 runner also passes the toolchain's shared libraries. BSD guests use a minimal base system from the selected release. BSD and illumos guests provide a private writable `/tmp`. The guest does not share the host working directory or inherit host environment variables. The `package` input is unsupported.

This runner sets `RUST_TEST_THREADS=1` in the guest as with [qemu-user runner](#qemu-user-runner).

<!-- omit in toc -->
#### <a name="valgrind-runner"></a>valgrind runner

**Note:** binfmt does not work with this runner.

The current default Valgrind version is 3.28.1.

The current default arguments passed to Valgrind is `-v --error-exitcode=1 --error-limit=no --leak-check=full --track-origins=yes --fair-sched=yes --gen-suppressions=all`. You can override it by setting the `CARGO_TARGET_<target name in upper underscore format>_RUNNER` environment variable.

See "test-valgrind" job in [our CI config](https://github.com/taiki-e/setup-cross-toolchain-action/blob/HEAD/.github/workflows/ci.yml) for basic usage with x86_64/i686/aarch64/armv7hf.
See "valgrind-cross" job in [atomic-maybe-uninit's CI config](https://github.com/taiki-e/atomic-maybe-uninit/blob/HEAD/.github/workflows/ci.yml) for how to run tests with valgrind on powerpc64le/s390x/riscv64.

### Linux (musl)

| libc | GCC | C++ | test |
| ---- | --- | --- | ---- |
| musl 1.2 / 1.1 \[1] | 9 | ? (libstdc++) | ✓ |

\[1]: [1.2 on Rust 1.71+](https://github.com/rust-lang/rust/pull/107129), otherwise 1.1. 1.1 toolchain is with a patch that fixes CVE-2020-28928.<br>

**Supported targets:**

| target | host | runner | note |
| ------ | ---- | ------ | ---- |
| [`aarch64-unknown-linux-musl`](https://doc.rust-lang.org/rustc/platform-support/aarch64-unknown-linux-musl.html) | x86_64/aarch64 Linux | native (default, aarch64 host only), qemu-user | |
| `arm-unknown-linux-musleabi` | x86_64 Linux | qemu-user | |
| `arm-unknown-linux-musleabihf` | x86_64 Linux | qemu-user | |
| `armv5te-unknown-linux-musleabi` | x86_64 Linux | qemu-user | |
| `armv7-unknown-linux-musleabi` | x86_64 Linux | qemu-user | |
| `armv7-unknown-linux-musleabihf` | x86_64/aarch64 Linux | native (default, aarch64 host only), qemu-user | |
| `i586-unknown-linux-musl` | x86_64 Linux | native (x86_64 host only), qemu-user (default) | [Demotion to tier 3 is proposed](https://github.com/rust-lang/compiler-team/issues/1054) |
| `i686-unknown-linux-musl` | x86_64 Linux | native (default, x86_64 host only), qemu-user | |
| [`powerpc64le-unknown-linux-musl`](https://doc.rust-lang.org/rustc/platform-support/powerpc64le-unknown-linux-musl.html) | x86_64 Linux | qemu-user | |
| [`riscv64gc-unknown-linux-musl`](https://doc.rust-lang.org/rustc/platform-support/riscv64gc-unknown-linux-musl.html) | x86_64 Linux | qemu-user | |
| `x86_64-unknown-linux-musl` | x86_64 Linux | native (default, x86_64 host only), qemu-user | |

(Other `*-linux-musl*` targets supported by [rust-cross-toolchain](https://github.com/taiki-e/rust-cross-toolchain#linux-musl) may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

For the `qemu-user` runner, see ["qemu-user runner" section for linux-gnu targets](#qemu-user-runner).

### Linux (uClibc)

| libc | GCC | C++ | test | host |
| ---- | --- | --- | ---- | ---- |
| uClibc-ng 1.0.34 | 10 | ✓ (libstdc++) | ✓ | x86_64 Linux (glibc 2.17+) |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| `armv5te-unknown-linux-uclibceabi` | qemu-user | tier3 |
| [`armv7-unknown-linux-uclibceabi`](https://doc.rust-lang.org/rustc/platform-support/armv7-unknown-linux-uclibceabi.html) | qemu-user | tier3 |
| [`armv7-unknown-linux-uclibceabihf`](https://doc.rust-lang.org/rustc/platform-support/armv7-unknown-linux-uclibceabihf.html) | qemu-user | tier3 |
| `mips-unknown-linux-uclibc` | qemu-user | tier3 |
| `mipsel-unknown-linux-uclibc` | qemu-user | tier3 |

For the `qemu-user` runner, see ["qemu-user runner" section for linux-gnu targets](#qemu-user-runner).

### Android

| NDK | C++ | test | host |
| ----- | --- | ---- | ---- |
| \[1] | ✓ (libc++) | ✓ | x86_64 Linux (glibc 2.17+) |

\[1]: NDK r26d (Clang 17) on [Rust 1.82+](https://github.com/rust-lang/rust/pull/120593), otherwise NDK r25b (Clang 14)<br>

**Note:** By making use of these targets you accept the [Android SDK License](https://developer.android.com/studio/terms)

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-linux-android`](https://doc.rust-lang.org/rustc/platform-support/android.html) | [qemu-user](#qemu-user-runner) | API level 21+ |
| [`arm-linux-androideabi`](https://doc.rust-lang.org/rustc/platform-support/android.html) | [qemu-user](#qemu-user-runner) | [Demotion to tier 3 is proposed](https://github.com/rust-lang/compiler-team/issues/1061) |
| [`armv7-linux-androideabi`](https://doc.rust-lang.org/rustc/platform-support/android.html) | [qemu-user](#qemu-user-runner) | |
| [`i686-linux-android`](https://doc.rust-lang.org/rustc/platform-support/android.html) | native (default), [qemu-user](#qemu-user-runner) | |
| [`thumbv7neon-linux-androideabi`](https://doc.rust-lang.org/rustc/platform-support/android.html) | [qemu-user](#qemu-user-runner) | |
| [`x86_64-linux-android`](https://doc.rust-lang.org/rustc/platform-support/android.html) | native (default), [qemu-user](#qemu-user-runner) | API level 21+ |

(Other `*-android*` targets supported by [rust-cross-toolchain](https://github.com/taiki-e/rust-cross-toolchain#android) may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

**Supported API levels:**

| API level | note |
| --------- | ---- |
| 34 | Rust 1.82+ \[1] |
| 26-33 | \[1] |
| 25 | Rust 1.82+ \[1] |
| 22-24 | |
| 21 | default on Rust [1.82+](https://github.com/rust-lang/rust/pull/120593) \[2] |
| 19 | default on Rust pre-1.82 \[2] |

\[1]: This action currently uses an API level 24 system image for the runner, so `cargo test` and `cargo run` may not work when API level 25+ is specified.<br>
\[2]: For targets with a higher API level requirement, that API level becomes the default.<br>

You can select/pin the API level by using `@` syntax in `target` option. For example:

```yaml
- uses: taiki-e/setup-cross-toolchain-action@v1
  with:
    target: aarch64-linux-android@24
```

### FreeBSD

| C++ | test | host |
| --- | ---- | ---- |
| ✓ (libc++) | ✓ (optional) | Ubuntu, Debian |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-unknown-freebsd`](https://doc.rust-lang.org/rustc/platform-support/freebsd.html) | [qemu-system](#qemu-system-runner) (optional) | |
| [`i686-unknown-freebsd`](https://doc.rust-lang.org/rustc/platform-support/freebsd.html) | [qemu-system](#qemu-system-runner) (optional) | [Removed in FreeBSD 15](https://www.freebsd.org/releases/15.0R/relnotes/#architectures) |
| [`powerpc64-unknown-freebsd`](https://doc.rust-lang.org/rustc/platform-support/freebsd.html) | [qemu-system](#qemu-system-runner) (optional) | tier3, FreeBSD 13+ |
| [`powerpc64le-unknown-freebsd`](https://doc.rust-lang.org/rustc/platform-support/freebsd.html) | [qemu-system](#qemu-system-runner) (optional) | tier3, FreeBSD 13+ |
| [`x86_64-unknown-freebsd`](https://doc.rust-lang.org/rustc/platform-support/freebsd.html) | [qemu-system](#qemu-system-runner) (optional) | |

(Other `*-freebsd*` targets supported by [rust-cross-toolchain](https://github.com/taiki-e/rust-cross-toolchain#freebsd) may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

The optional runner uses FreeBSD 15.2, independently of the toolchain version selected below. The i686 runner uses the 32-bit libraries on an amd64 guest.

**Supported FreeBSD versions:**

| FreeBSD | Clang | note |
| ------- | ----- | ---- |
| 15 | 19 (21 on Ubuntu 26.04) | |
| 14 | 19 (21 on Ubuntu 26.04) | default on Rust [1.97+](https://github.com/rust-lang/rust/pull/156607) \[1] |
| 13 | 19 (21 on Ubuntu 26.04) | *EoL on [2026-04-30](https://www.freebsd.org/security/unsupported/)* |
| 12 | \[2] | default on Rust pre-1.97 \[1], *EoL on [2023-12-31](https://www.freebsd.org/security/unsupported/)* |

\[1]: For targets with a higher version requirement, that version becomes the default.<br>
\[2]: Clang 21 on Ubuntu 26.04, Clang 19 on Debian 13, Clang 18 on Ubuntu 24.04, Clang 13 on Ubuntu 18.04, otherwise Clang 15.<br>

You can select/pin the version by using `@` syntax in `target` option. For example:

```yaml
- uses: taiki-e/setup-cross-toolchain-action@v1
  with:
    target: x86_64-unknown-freebsd@15
```

### NetBSD

| C++ | test | host |
| --- | ---- | ---- |
| ✓ (libstdc++) | ✓ (optional) | x86_64 Linux (glibc 2.27+) |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-unknown-netbsd`](https://doc.rust-lang.org/rustc/platform-support/netbsd.html) | [qemu-system](#qemu-system-runner) (optional) | tier3, NetBSD 9+ |
| [`x86_64-unknown-netbsd`](https://doc.rust-lang.org/rustc/platform-support/netbsd.html) | [qemu-system](#qemu-system-runner) (optional) | |

The optional runner uses NetBSD 11.1, independently of the toolchain version selected below.

(Other `*-netbsd*` targets supported by [rust-cross-toolchain](https://github.com/taiki-e/rust-cross-toolchain#netbsd) may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

**Supported NetBSD versions:**

| NetBSD | GCC | note |
| ------ | --- | ---- |
| 11 | 12 | |
| 10 | 10 | default on Rust [1.99+](https://github.com/rust-lang/rust/pull/158734) \[1] |
| 9 | 7 | default on Rust [1.67](https://github.com/rust-lang/rust/pull/103709)-1.98 \[1], *EoL on [2026-08-31](https://www.netbsd.org/releases/formal.html#history)* |
| 8 | 5 | default on Rust pre-1.67 \[1], *EoL on [2024-05-04](https://www.netbsd.org/releases/formal.html#history)* |

\[1]: For targets with a higher version requirement, that version becomes the default.<br>

You can select/pin the version by using `@` syntax in `target` option. For example:

```yaml
- uses: taiki-e/setup-cross-toolchain-action@v1
  with:
    target: x86_64-unknown-netbsd@11
```

### OpenBSD

| OpenBSD | Clang | C++ | test | host |
| ------- | ----- | --- | ---- | ---- |
| 8.0 | 21 | ✓ (libc++) | ✓ (optional) | Ubuntu, Debian |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-unknown-openbsd`](https://doc.rust-lang.org/rustc/platform-support/openbsd.html) | [qemu-system](#qemu-system-runner) (optional) | tier3 |
| [`powerpc64-unknown-openbsd`](https://doc.rust-lang.org/rustc/platform-support/openbsd.html) | [qemu-system](#qemu-system-runner) (optional) | tier3 |
| [`x86_64-unknown-openbsd`](https://doc.rust-lang.org/rustc/platform-support/openbsd.html) | [qemu-system](#qemu-system-runner) (optional) | tier3 |

### DragonFly BSD

| DragonFly BSD | Clang | C++ | test | host |
| ------------- | ----- | --- | ---- | ---- |
| 6.4.2 | 19 (21 on Ubuntu 26.04) | ✓ (libstdc++) | ✓ (optional) | Ubuntu, Debian |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| `x86_64-unknown-dragonfly` | [qemu-system](#qemu-system-runner) (optional) | tier3 |

### illumos

| libc | GCC | C++ | test | host |
| ---- | --- | --- | ---- | ---- |
| illumos 20210501 | 8 | ✓ (libstdc++) | ✓ (optional) | x86_64 Linux (any libc) |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`x86_64-unknown-illumos`](https://doc.rust-lang.org/rustc/platform-support/illumos.html) | [qemu-system](#qemu-system-runner) (optional) | |

The optional x86_64 runner uses the OmniOS r151060 installer.

### Fuchsia

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-unknown-fuchsia`](https://doc.rust-lang.org/rustc/platform-support/fuchsia.html) | [qemu-system](#qemu-system-runner) (optional) | experimental |
| [`x86_64-unknown-fuchsia`](https://doc.rust-lang.org/rustc/platform-support/fuchsia.html) | [qemu-system](#qemu-system-runner) (optional) | experimental |

The action installs the sysroot from Fuchsia SDK 33.20260909.5.1 and a linker wrapper for Rust on Linux. It does not install a C/C++ toolchain.

The optional runner uses the SDK's QEMU and `ffx test run` on x86_64 Linux. It reports success or failure without preserving the exact exit code. Overriding the QEMU version is unsupported.

On GitHub-hosted runners, the emulator and package server are reused within the job by default. Each executable runs as a separate test component. Invocations are serialized and share the guest kernel and network stack. Before submitting a test, the runner checks that the emulator is running and the registered package server is serving the expected repository. If either check fails, the runner starts a new instance. A test failure discards the guest without retrying the test. Set `FUCHSIA_REUSE_EMULATOR=0` on the steps that run tests if they need a fresh VM or must run concurrently.

On self-hosted runners, reuse is disabled by default. Set `FUCHSIA_REUSE_EMULATOR=1` only on disposable runners, as background processes and files in `/tmp` can remain after the job.

Tests run in the system test realm with access to TCP and UDP sockets. The SDK does not support binding Unix domain sockets to filesystem paths.

### WASI

| libc | Clang | C++ | test | host |
| ---- | ----- | --- | ---- | ---- |
| wasi-sdk 34 | 23 | ? (libc++) | ✓ | Linux (glibc 2.28+) |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`wasm32-wasip1`](https://doc.rust-lang.org/rustc/platform-support/wasm32-wasip1.html) | wasmtime | |
| [`wasm32-wasip1-threads`](https://doc.rust-lang.org/rustc/platform-support/wasm32-wasip1-threads.html) | wasmtime | |
| [`wasm32-wasip2`](https://doc.rust-lang.org/rustc/platform-support/wasm32-wasip2.html) | wasmtime | \[1] |
| [`wasm32-wasip3`](https://doc.rust-lang.org/rustc/platform-support/wasm32-wasip3.html) | wasmtime | \[1] |
| `wasm32-wasi` | wasmtime | [Removed in Rust 1.84](https://blog.rust-lang.org/2024/04/09/updates-to-rusts-wasi-targets) |

\[1]: binfmt does not work due to `.wasm` file in this target is not marked as executable.

### Windows (MinGW)

| C++ | test |
| --- | ---- |
| ✓ (libstdc++) | ✓ |

**Supported targets:**

| target | host | runner | note |
| ------ | ---- | ------ | ---- |
| [`x86_64-pc-windows-gnu`](https://doc.rust-lang.org/rustc/platform-support/windows-gnu.html) | Windows, Ubuntu (22.04, 24.04, 26.04), Debian (11-13) \[1] | native (Windows host) / wine (Linux host) | |

\[1]: [GCC 13](https://packages.ubuntu.com/en/resolute/gcc-mingw-w64-base), [MinGW-w64 13](https://packages.ubuntu.com/en/resolute/mingw-w64-x86-64-dev) on Ubuntu 26.04. [GCC 13](https://packages.ubuntu.com/en/noble/gcc-mingw-w64-base), [MinGW-w64 11](https://packages.ubuntu.com/en/noble/mingw-w64-x86-64-dev) on Ubuntu 24.04. [GCC 10](https://packages.ubuntu.com/en/jammy/gcc-mingw-w64-base), [MinGW-w64 8](https://packages.ubuntu.com/en/jammy/mingw-w64-x86-64-dev) on Ubuntu 22.04. [GCC 14](https://packages.debian.org/en/trixie/gcc-mingw-w64-base), [MinGW-w64 12](https://packages.debian.org/en/trixie/mingw-w64-x86-64-dev) on Debian 13. [GCC 12](https://packages.debian.org/en/bookworm/gcc-mingw-w64-base), [MinGW-w64 10](https://packages.debian.org/en/bookworm/mingw-w64-x86-64-dev) on Debian 12. [GCC 10](https://packages.debian.org/en/bullseye/gcc-mingw-w64-base), [MinGW-w64 8](https://packages.debian.org/en/bullseye/mingw-w64-x86-64-dev) on Debian 11.<br>

On Windows host, GitHub-provided Windows runners support cross-compile for other architectures or environments, so this action just runs `rustup target add` and/or sets some environment variables.

(Other Windows targets may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

On Linux host, this action installs MinGW toolchain and Wine.

<!-- omit in toc -->
#### <a name="wine-runner"></a>wine runner

The current default Wine version is 10.0.

You can select/pin the version by using `wine` input option, or `@` syntax in `runner` input option (if both are set, the latter is preferred). For example:

```yaml
- uses: taiki-e/setup-cross-toolchain-action@v1
  with:
    target: x86_64-pc-windows-gnu
    wine: '9.22'
```

```yaml
- uses: taiki-e/setup-cross-toolchain-action@v1
  with:
    target: x86_64-pc-windows-gnu
    runner: wine@9.22
```

### Windows (LLVM MinGW)

| libc | Clang | C++ | test |
| ---- | ----- | --- | ---- |
| Mingw-w64 7c9cfe6 | 18 | ✓ (libc++) | ✓ |

**Supported targets:**

| target | host | runner | note |
| ------ | ---- | ------ | ---- |
| [`aarch64-pc-windows-gnullvm`](https://doc.rust-lang.org/rustc/platform-support/windows-gnullvm.html) | Windows (aarch64 only), Ubuntu (22.04, 24.04, 26.04) | native (on Windows) / wine (otherwise) | |
| [`i686-pc-windows-gnullvm`](https://doc.rust-lang.org/rustc/platform-support/windows-gnullvm.html) | Ubuntu (22.04, 24.04, 26.04) | wine | |
| [`x86_64-pc-windows-gnullvm`](https://doc.rust-lang.org/rustc/platform-support/windows-gnullvm.html) | Windows (x86_64 only), Ubuntu (22.04, 24.04, 26.04) | native (on Windows) / wine (otherwise) | |

For the `wine` runner for {i686,x86_64}-pc-windows-gnullvm, see ["wine runner" section for windows-gnu targets](#wine-runner).

The `wine` runner for aarch64-pc-windows-gnullvm is AArch64 Wine running on qemu-user; specifying the Wine version is not yet supported, but the QEMU version can be specified by using `qemu` input option like Linux targets.

### Windows (MSVC)

| C++ | test | host |
| --- | ---- | ---- |
| ✓ | ✓ | Windows |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-pc-windows-msvc`](https://doc.rust-lang.org/rustc/platform-support/windows-msvc.html) | native (aarch64 host only) | |
| [`i686-pc-windows-msvc`](https://doc.rust-lang.org/rustc/platform-support/windows-msvc.html) | native | |
| [`x86_64-pc-windows-msvc`](https://doc.rust-lang.org/rustc/platform-support/windows-msvc.html) | native | |
| `i586-pc-windows-msvc` | native | [Removed in Rust 1.87](https://github.com/rust-lang/rust/pull/137957) |

GitHub-hosted Windows runners support cross-compile for other MSVC targets, so this action just runs `rustup target add` and/or sets some environment variables.

(Other Windows targets may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

### macOS

| C++ | test | host |
| --- | ---- | ---- |
| ✓ | ✓ | macOS |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-apple-darwin`](https://doc.rust-lang.org/rustc/platform-support/apple-darwin.html) | native (aarch64 host only) | |
| [`x86_64-apple-darwin`](https://doc.rust-lang.org/rustc/platform-support/apple-darwin.html) | native | |
| [`x86_64h-apple-darwin`](https://doc.rust-lang.org/rustc/platform-support/x86_64h-apple-darwin.html) | native (x86_64 host only) | tier3 |

GitHub-hosted macOS runners support cross-compile for other Apple targets, so this action just runs `rustup target add` and/or sets some environment variables.

(Other macOS targets may also work, although this action's CI has not tested them. See also [Requirements of "Supported targets"](#requirements-of-supported-targets) section.)

### Mac Catalyst

| C++ | test | host |
| --- | ---- | ---- |
| ✓ | ✓ | macOS |

**Supported targets:**

| target | runner | note |
| ------ | ------ | ---- |
| [`aarch64-apple-ios-macabi`](https://doc.rust-lang.org/rustc/platform-support/apple-ios-macabi.html) | native (aarch64 host only) | |
| [`x86_64-apple-ios-macabi`](https://doc.rust-lang.org/rustc/platform-support/apple-ios-macabi.html) | native (x86_64 host only)) | |

GitHub-hosted macOS runners support cross-compile for other Apple targets, so this action just runs `rustup target add` and/or sets some environment variables.

### Requirements of "Supported targets"

The requirement for a target to be documented as "Supported targets" is that the target can compile a simple Rust binary (with C & C++ dependencies, unless otherwise stated) using the toolchain installed using this action and that the compiled binary can actually be executed on at least one of a real machine, VM, or emulator.

## Security

The `@v<major>` tags are updated with each release. If you want to enhance workflow stability and security against supply chain attacks, consider using the `@v<major>.<minor>.<patch>` tag or their hash to pin the version and regularly updating with dependency cooldown. Since all releases are immutable, pinning the version in either way should have the same effect.

## Compatibility

This action has been tested for GitHub-hosted runners (Ubuntu, macOS, Windows) and containers (Ubuntu, Debian).

To use this action in self-hosted runners or in containers, at least the following tools are required:

- bash
- rustup, cargo, rustc

Currently, when using this action with containers, `--privileged` option is required (due to binfmt).

```yaml
container:
  image: '...'
  options: --privileged
```

Note that what this action installs for its setup (such as above tools) is considered an implementation detail if they are installed by this action's side, and there is no guarantee that they will be available in subsequent steps, because this action is not an action for installing those tools.

## Related Projects

- [rust-cross-toolchain]: Toolchains for cross compilation and cross testing for Rust.
- [install-action]: GitHub Action for installing development tools (mainly from GitHub Releases).
- [cache-cargo-install-action]: GitHub Action for `cargo install` with cache.
- [create-gh-release-action]: GitHub Action for creating GitHub Releases based on changelog.
- [upload-rust-binary-action]: GitHub Action for building and uploading Rust binary to GitHub Releases.
- [checkout-action]: GitHub Action for checking out a repository. (Simplified actions/checkout alternative that does not depend on Node.js.)

[cache-cargo-install-action]: https://github.com/taiki-e/cache-cargo-install-action
[checkout-action]: https://github.com/taiki-e/checkout-action
[create-gh-release-action]: https://github.com/taiki-e/create-gh-release-action
[install-action]: https://github.com/taiki-e/install-action
[rust-cross-toolchain]: https://github.com/taiki-e/rust-cross-toolchain
[upload-rust-binary-action]: https://github.com/taiki-e/upload-rust-binary-action

## License

Licensed under either of [Apache License, Version 2.0](LICENSE-APACHE) or
[MIT license](LICENSE-MIT) at your option.

Unless you explicitly state otherwise, any contribution intentionally submitted
for inclusion in the work by you, as defined in the Apache-2.0 license, shall
be dual licensed as above, without any additional terms or conditions.
