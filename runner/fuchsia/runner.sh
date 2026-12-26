#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Based on https://github.com/taiki-e/portable-atomic/blob/45ba8a5f33110a5a3b52d9a26f63e4a34e155e68/.github/workflows/ci.yml#L683-L896
set -CeEuo pipefail
IFS=$'\n\t'

root=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
target="${0##*/}"
target="${target%-qemu-system-runner}"
tools="${root}/sdk/tools/x64"
binary="$1"
if [[ "${binary}" != /* ]]; then
  binary="${PWD}/${binary}"
fi
shift
target_libdir=$(rustc --print target-libdir --target "${target}")

# Keep the QEMU socket path short. Each invocation needs its own emulator,
# repository, and test results, even when Cargo runs several binaries at once.
tmp=$(mktemp -d /tmp/fuchsia.XXXXXXXXXX)
emu_started=
server_started=
ffx() {
  HOME="${tmp}/home" FFX_ISOLATE_DIR="${tmp}/isolate" \
    TMP="${tmp}" TEMP="${tmp}" TMPDIR="${tmp}" TEMPDIR="${tmp}" \
    "${tools}/ffx" "$@"
}
cleanup() {
  local status=$?
  if [[ "${status}" -ne 0 ]]; then
    local log
    for log in "${tmp}/emulator.log" "${tmp}/emulator.log.serial"; do
      if [[ -f "${log}" ]]; then
        tail -n 100 -- "${log}" >&2 || true
      fi
    done
  fi
  if [[ -n "${server_started:-}" ]]; then
    ffx repository server stop fuchsia-test || true
  fi
  if [[ -n "${emu_started:-}" ]]; then
    ffx emu stop || true
  fi
  rm -rf -- "${tmp:?}"
  exit "${status}"
}
trap -- cleanup EXIT
mkdir -p -- "${tmp}"/{home,isolate,meta,output}
case "${target}" in
  aarch64-*)
    arch=arm64
    printf '{"args":["-cpu","cortex-a76"]}\n' >"${tmp}/dev.json"
    options=(--accel none --dev-config "${tmp}/dev.json")
    ;;
  x86_64-*)
    arch=x64
    options=(--accel auto)
    ;;
esac
# Keep host paths (which can contain newlines) out of the line-based manifest.
ln -s -- "${binary}" "${tmp}/binary"
ln -s -- "${root}/sdk/arch/${arch}" "${tmp}/arch"
ln -s -- "${target_libdir}" "${tmp}/rustlib"
ffx config analytics disable >/dev/null
ffx config set log.dir "${tmp}"
ffx config set test.is_isolated true
ffx config set test.experimental_structured_output true

# elf_test_runner runs the entire executable as one test case. Pass Cargo's
# arguments through unchanged (the executable need not use libtest).
cat >"${tmp}/meta/t.cml" <<'CML'
{
    program: {
        runner: "elf_test_runner",
        binary: "bin/t",
        forward_stderr_to: "log",
        forward_stdout_to: "log",
        environ: ["CI=true", "GITHUB_ACTIONS=true", "RUST_BACKTRACE=1", "RUST_TEST_THREADS=1", "RUST_TEST_TMPDIR=/tmp"],
    },
    capabilities: [{ protocol: "fuchsia.test.Suite" }],
    expose: [{ protocol: "fuchsia.test.Suite", from: "self" }],
    use: [{ storage: "tmp", path: "/tmp" }],
}
CML
"${tools}/cmc" compile "${tmp}/meta/t.cml" --output "${tmp}/meta/t.cm"
printf '{"name":"t","version":"0"}\n' >"${tmp}/meta/package"
{
  printf 'meta/package=%s/meta/package\nmeta/t.cm=%s/meta/t.cm\n' "${tmp}" "${tmp}"
  printf 'bin/t=%s/binary\n' "${tmp}"
  printf 'lib/ld.so.1=%s/arch/sysroot/dist/lib/ld.so.1\nlib/libfdio.so=%s/arch/dist/libfdio.so\n' "${tmp}" "${tmp}"
  for lib in "${tmp}/rustlib"/lib{std,test}-*.so; do
    if [[ -f "${lib}" ]]; then
      printf 'lib/%s=%s\n' "${lib##*/}" "${lib}"
    fi
  done
} >"${tmp}/t.manifest"
api_level=$(ffx --machine json version | jq -er '.tool_version.api_level')
ffx package build "${tmp}/t.manifest" -o "${tmp}" --api-level "${api_level}"
ffx repository create "${tmp}/repo"
ffx repository publish --package "${tmp}/package_manifest.json" "${tmp}/repo"

emu_started=1
ffx emu start "${root}/product-bundle" \
  --headless --engine qemu --log "${tmp}/emulator.log" --net user --startup-timeout 600 "${options[@]}"
server_started=1
ffx repository server start \
  --background --address '[::]:0' --repo-path "${tmp}/repo" --repository fuchsia-test
ffx target repository register --repository fuchsia-test
test_url='fuchsia-pkg://fuchsia-test/t#meta/t.cm'
status=0
ffx test run "${test_url}" \
  --min-severity-logs TRACE --timeout 360 --output-directory "${tmp}/output" -- "$@" || status=$?

# A failed ffx invocation may be a test failure or a runner error.
# Require the requested suite and elf_test_runner's single "main" case.
# https://fuchsia.googlesource.com/fuchsia/+/refs/heads/releases/f33/src/sys/test_runners/elf/src/test_server.rs#42
outcome=$(jq -ers --arg url "${test_url}" '
  select(length == 1) | .[0].data |
  select(.suites | type == "array" and length == 1) |
  .suites[0] as $suite |
  select($suite.cases | type == "array" and length == 1) |
  select($suite.name == $url and $suite.cases[0].name == "main") |
  select(.outcome == $suite.outcome and .outcome == $suite.cases[0].outcome) |
  .outcome | select(. == "PASSED" or . == "FAILED")
' "${tmp}/output/run_summary.json") || outcome=''
if [[ "${outcome}" == FAILED ]]; then
  printf >&2 'error: Fuchsia guest reported failure\n'
  exit 1
fi
if [[ "${status}" != 0 || "${outcome}" != PASSED ]]; then
  printf >&2 'error: Fuchsia guest result unavailable or inconsistent (ffx exit %s)\n' "${status}"
  exit 2
fi
