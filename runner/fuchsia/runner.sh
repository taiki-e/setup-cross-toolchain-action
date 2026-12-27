#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Based on https://github.com/taiki-e/portable-atomic/blob/45ba8a5f33110a5a3b52d9a26f63e4a34e155e68/.github/workflows/ci.yml#L683-L896
set -CeEuo pipefail
IFS=$'\n\t'

root=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=runner/host.sh
. "${root}/host.sh" --

target="${0##*/}"
target="${target%-qemu-system-runner}"
tools="${root}/sdk/tools/x64"
# Cargo may unlink or replace the executable while we wait for a guest.
exec 5<"$1"
shift
target_libdir=$(rustc --print target-libdir --target "${target}")

# Serialize publication and execution. Take the instance out of
# circulation until the test succeeds.
reuse=''
if [[ "${FUCHSIA_REUSE_EMULATOR:-}" == 1 || (-z "${FUCHSIA_REUSE_EMULATOR:-}" && "${RUNNER_ENVIRONMENT:-}" == github-hosted) ]]; then
  exec 9>>"${root}/lock"
  trap -- 'kill -- "${vm_pid}" 2>/dev/null || true' EXIT
  lock_vm || {
    printf >&2 'error: could not lock the Fuchsia emulator\n'
    exit 2
  }
  trap - EXIT
  reuse=1
fi

exec_ffx() {
  local parent="$1"
  shift
  # Do not leak caller descriptors to the emulator or repository server.
  close_fds
  # Keep the SDK's fallback registry private if the instance loses its config.
  HOME="${instance}/home" XDG_STATE_HOME="${instance}/state" FFX_ISOLATE_DIR="${instance}/isolate" \
    TMP="${instance}" TEMP="${instance}" TMPDIR="${instance}" TEMPDIR="${instance}" \
    exec "${pdeathsig[@]}" "${check_parent[@]}" "${parent}" "${tools}/ffx" "$@"
}
run_client() {
  # A foreground command can swallow SIGINT sent to the runner
  # alone, even during a long test or emulator startup.
  local status=0
  "$@" &
  vm_pid=$!
  wait "${vm_pid}" || status=$?
  vm_pid=''
  return "${status}"
}
ffx() {
  # The private cleanup reader may need to run ffx after the runner exits.
  run_client exec_ffx "${BASHPID}" "$@"
}
# Keep ffx out of pipelines and command substitutions.
# The runner must wait for the client directly to handle cancellation.
ffx_json() {
  ffx --machine json "$@" >|"${instance}/ffx.json"
}
# ffx can serve targets.json even when a numbered file is missing.
# Publishing then resets the affected metadata versions to 1. Check
# the current versions without scanning the entire version history.
repository_files() {
  local repo="${instance}/repo/repository" versions
  mapfile -t versions < <(jq -er '.signed.version' "${repo}"/{snapshot,targets}.json)
  [[ ${#versions[@]} -eq 2 ]] || return 1
  LC_ALL=C TZ=UTC0 stat -c '%d:%i:%s:%z' -- "${instance}/repo/keys"/*.json \
    "${repo}"/{*root,snapshot,targets,timestamp}.json "${repo}/${versions[0]}.snapshot.json" "${repo}/${versions[1]}.targets.json" \
    "${repo}/blobs/1"/*
}
server_ready() {
  local address files
  files=$(repository_files 2>/dev/null) || return 1
  [[ -f "${instance}/metadata" && "$(<"${instance}/metadata")" == "${files}" ]] || return 1
  # A listed server can be unresponsive or listening on a different
  # port than the one registered in the guest. Keep the PID usable
  # for cleanup even if the temporary directory disappears later.
  [[ -f "${instance}/address" && -s "${server_pid_file}" ]] || return 1
  address=$(<"${instance}/address")
  [[ "${address}" =~ ^127[.]0[.]0[.]1:[0-9]+$ ]] || return 1
  ffx_json repository server list --name fuchsia-test || return 1
  jq -e --arg address "${address}" --arg pid "$(<"${server_pid_file}")" '
    .ok.data | select(length == 1) | .[0] |
    .address == $address and "\(.pid)" == $pid
  ' "${instance}/ffx.json" >/dev/null || return 1
  run_client "${runner_child[@]}" curl -q -fs --max-time 3 --noproxy '*' "http://${address}/fuchsia-test/targets.json" \
    >|"${instance}/targets.json" 5<&- 9>&- || return 1
  jq -e --slurpfile local "${instance}/repo/repository/targets.json" '. == $local[0]' "${instance}/targets.json" >/dev/null
}
# The SDK's stop command trusts the PID in the registry, even after
# PID reuse. Only stop the exact ffx process serving this instance.
server_process() {
  [[ "$1" =~ ^[1-9][0-9]*$ && /proc/$1/exe -ef "${tools}/ffx" ]] \
    && LC_ALL=C grep -F -zxq -- "${instance}/repo" "/proc/$1/cmdline" 2>/dev/null
}
valid_instance() {
  [[ "${instance}" =~ ^/tmp/fuchsia\.[a-zA-Z0-9]{10}$ && ! -L "${instance}" ]] || return 1
  if [[ ! -d "${instance}" || "${instance}/lock" -ef "${root}/lock" ]]; then
    return 0
  fi
  # The owner link can be missing or dangling after moving the toolchain.
  # Only restore it if this runner still owns the live repository server.
  [[ ! -e "${instance}/lock" && -s "${server_pid_file}" ]] \
    && server_process "$(<"${server_pid_file}")" \
    && ln -sfT -- "${root}/lock" "${instance}/lock"
}
stop_server() {
  local file pid
  # The server can start even if listing it to save its PID failed.
  for file in "${server_pid_file}" "${instance}/servers"/*.json; do
    [[ -s "${file}" ]] || continue
    if [[ "${file}" == *.json ]]; then
      pid=$(jq -er '.pid' "${file}") || continue
    else
      pid=$(<"${file}")
    fi
    if server_process "${pid}"; then
      kill -KILL -- "${pid}" 2>/dev/null || true
      return 0
    fi
  done
  return 1
}
stop_instance() {
  # The SDK can detach the server before writing its registry entry.
  # An empty PID file also records interrupted startup for the next
  # runner if the previous one was killed before running its EXIT trap.
  local attempt
  for attempt in {1..21}; do
    if stop_server || [[ ! -e "${server_pid_file}" || -s "${server_pid_file}" || "${attempt}" == 21 ]]; then
      break
    fi
    sleep 0.05
  done
  if [[ -n "${emu_started}" && -d "${instance}/isolate" ]]; then
    ffx emu stop || true
  fi
  emu_started=''
  rm -rf -- "${instance:?}"
  if [[ -n "${reuse}" ]]; then
    rm -f -- "${root}/active" "${root}/instance" "${server_pid_file}"
  fi
}
cleanup_private() {
  # An interrupted private run has no next caller to stop the emulator.
  emu_started=1
  stop_instance
}
cleanup() {
  local status=$?
  if [[ -n "${vm_pid}" ]]; then
    kill -- "${vm_pid}" 2>/dev/null || true
  fi
  if [[ "${status}" -ne 0 ]]; then
    local log
    for log in "${instance}/emulator.log" "${instance}/emulator.log.serial"; do
      if [[ -f "${log}" ]]; then
        tail -n 100 -- "${log}" >&2 || true
      fi
    done
  fi
  stop_instance
  finish_cleanup
  exit "${status}"
}

# Keep the shared server PID alongside the instance link so it survives
# removal of the temporary directory between workflow steps.
server_pid_file="${root}/server.pid"
emu_started=''
if [[ -n "${reuse}" && (-L "${root}/instance" || -L "${root}/active") ]]; then
  # Keep the active link even between tests so a lost ready link
  # cannot strand a server. Only a successful test publishes both.
  abandoned=''
  active=''
  if [[ -L "${root}/active" ]]; then
    active=$(readlink -- "${root}/active")
  fi
  instance="${active}"
  if [[ ! -L "${root}/instance" ]]; then
    abandoned=1
  else
    # A stale active link can point to a different runner or an older
    # guest. Prefer the ready link if it identifies our live server.
    if [[ ! -d "${instance}" ]] || ! valid_instance; then
      instance=$(readlink -- "${root}/instance")
    elif [[ ! "${root}/instance" -ef "${root}/active" ]]; then
      ready=$(readlink -- "${root}/instance")
      if [[ -s "${server_pid_file}" ]] && instance="${ready}" server_process "$(<"${server_pid_file}")"; then
        instance="${ready}"
      else
        abandoned=1
      fi
    fi
    if [[ "${instance}" == "${active}" ]]; then
      rm -- "${root}/instance"
    else
      mv -T -- "${root}/instance" "${root}/active"
    fi
  fi
  if ! valid_instance; then
    rm -- "${root}/active"
    printf >&2 'error: invalid Fuchsia emulator directory\n'
    exit 2
  fi
  if [[ -d "${instance}" ]]; then
    emu_started=1
    trap -- cleanup EXIT
    # Either background process can exit between workflow steps.
    # Recover before submitting the test. Never retry a submitted test.
    if [[ -n "${abandoned}" || -e "${instance}/test" || -L "${instance}/test" ]] \
      || ! ffx_json emu list --only-running \
      || ! jq -e 'length == 1' "${instance}/ffx.json" >/dev/null \
      || ! server_ready; then
      stop_instance
      trap - EXIT
    fi
  else
    stop_server || true
    rm -f -- "${root}/active" "${server_pid_file}"
  fi
fi
if [[ -z "${emu_started}" ]]; then
  if [[ -n "${reuse}" && "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
    printf >&2 '::warning::Reusing the Fuchsia emulator leaves background processes and files in /tmp on the runner. Use a disposable runner.\n'
  fi
  # Keep the QEMU socket path short.
  instance=$(mktemp -d /tmp/fuchsia.XXXXXXXXXX)
  if [[ -z "${reuse}" ]]; then
    server_pid_file="${instance}/server.pid"
  fi
  trap -- cleanup EXIT
  if [[ -n "${reuse}" ]]; then
    ln -sT -- "${root}/lock" "${instance}/lock"
    ln -sT -- "${instance}" "${root}/active"
  else
    watch_cleanup "${instance}" cleanup_private
  fi
fi
tmp="${instance}/test"
mkdir -p -- "${tmp}"/{meta,output}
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
ln -s -- "${root}/sdk/arch/${arch}" "${tmp}/arch"
ln -s -- "${target_libdir}" "${tmp}/rustlib"
if [[ -z "${emu_started}" ]]; then
  mkdir -p -- "${instance}"/{home,isolate}
  ffx config analytics disable >/dev/null
  ffx config set log.dir "${instance}"
  # FFX_ISOLATE_DIR alone does not isolate the SDK's server registry.
  ffx config set repository.process_dir "${instance}/servers"
  ffx config set test.is_isolated true
  ffx config set test.experimental_structured_output true
  ffx repository create "${instance}/repo"
fi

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
    use: [
        { storage: "tmp", path: "/tmp" },
        { protocol: "fuchsia.posix.socket.Provider" },
    ],
}
CML
"${tools}/cmc" compile "${tmp}/meta/t.cml" --output "${tmp}/meta/t.cm"
printf '{"name":"t","version":"0"}\n' >"${tmp}/meta/package"
{
  printf 'meta/package=%s/meta/package\nmeta/t.cm=%s/meta/t.cm\n' "${tmp}" "${tmp}"
  printf 'bin/t=/proc/%s/fd/5\n' "$$"
  printf 'lib/ld.so.1=%s/arch/sysroot/dist/lib/ld.so.1\nlib/libfdio.so=%s/arch/dist/libfdio.so\n' "${tmp}" "${tmp}"
  for lib in "${tmp}/rustlib"/lib{std,test}-*.so; do
    if [[ -f "${lib}" ]]; then
      printf 'lib/%s=%s\n' "${lib##*/}" "${lib}"
    fi
  done
} >"${tmp}/t.manifest"
ffx_json version
api_level=$(jq -er '.tool_version.api_level' "${instance}/ffx.json")
ffx package build "${tmp}/t.manifest" -o "${tmp}" --api-level "${api_level}"
ffx repository publish --clean --package "${tmp}/package_manifest.json" "${instance}/repo"
exec 5<&-

if [[ -z "${emu_started}" ]]; then
  emu_started=1
  ffx emu start "${root}/product-bundle" \
    --headless --engine qemu --log "${instance}/emulator.log" --net user --startup-timeout 600 "${options[@]}"
  # Keep the server on loopback. QEMU user networking exposes the host
  # at 10.0.2.2, so ffx does not need to set up a tunnel.
  : >|"${server_pid_file}"
  ffx_json repository server start --background --no-device \
    --address 127.0.0.1:0 --repo-path "${instance}/repo" --repository fuchsia-test
  address=$(jq -er '.address' "${instance}/ffx.json")
  printf '%s\n' "${address}" >"${instance}/address"
  ffx_json repository server list --name fuchsia-test
  jq -er --arg address "${address}" '.ok.data[] | select(.address == $address) | .pid' "${instance}/ffx.json" >|"${server_pid_file}"
  ffx target repository register --repository fuchsia-test --address-override "10.0.2.2:${address##*:}"
fi
# Pin the package even when consecutive binaries have the same name.
hash=$(jq -er '.blobs[] | select(.path == "meta/") | .merkle' "${tmp}/package_manifest.json")
if [[ ! "${hash}" =~ ^[0-9a-f]{64}$ ]]; then
  printf >&2 'error: invalid Fuchsia package hash\n'
  exit 2
fi
test_url="fuchsia-pkg://fuchsia-test/t?hash=${hash}#meta/t.cm"
status=0
# The hermetic test realm does not offer the socket provider, even for loopback.
ffx test run --realm /core/testing/system-tests "${test_url}" \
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

if [[ -n "${reuse}" ]]; then
  # --clean replaces the metadata but keeps blobs from earlier tests.
  blobs=$(jq -r '.blobs | map(.merkle) | join(" ")' "${tmp}/package_manifest.json")
  for blob in "${instance}/repo/repository/blobs/1"/*; do
    if [[ "${blob##*/}" =~ ^[0-9a-f]{64}$ && " ${blobs} " != *" ${blob##*/} "* ]]; then
      rm -- "${blob}"
    fi
  done
  # Record only the current package after removing stale blobs.
  repository_files >|"${instance}/metadata"
  rm -rf -- "${tmp:?}"
  ln -sT -- "${instance}" "${root}/instance"
  trap - EXIT
fi
