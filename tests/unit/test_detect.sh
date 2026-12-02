#!/usr/bin/env bash
# test_detect.sh — 偵測函數:發行版 / init 系統 / CPU 架構
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

T="$(t_tmpdir)"

_os_release() { # content
  printf '%b' "$1" > "$T/os-release"
  export TSND_OS_RELEASE="$T/os-release"
}

test_detect_distro() {
  _os_release 'ID=debian\n'
  assert_eq "A1 debian" debian "$(detect_distro)"
  _os_release 'ID=ubuntu\n'
  assert_eq "A1 ubuntu" ubuntu "$(detect_distro)"
  _os_release 'ID=alpine\n'
  assert_eq "A1 alpine" alpine "$(detect_distro)"
  _os_release 'ID=linuxmint\nID_LIKE="ubuntu debian"\n'
  assert_eq "A1 ID_LIKE ubuntu" ubuntu "$(detect_distro)"
  _os_release 'ID=centos\nID_LIKE="rhel fedora"\n'
  assert_eq "A1 不支援輸出 unsupported" unsupported "$(detect_distro)"
  assert_fails "A1 不支援 rc1" detect_distro
  export TSND_OS_RELEASE="$T/no-such-os-release"
  assert_eq "A1 os-release 不存在輸出 unsupported" unsupported "$(detect_distro)"
  assert_fails "A1 os-release 不存在 rc1" detect_distro
  export TSND_OS_RELEASE=/etc/os-release
}

test_detect_init() {
  export TSND_PROC1_COMM="$T/proc1-comm"
  echo init > "$TSND_PROC1_COMM"
  local root="$T/initroot"
  rm -rf "$root"
  export TSND_INIT_PROBE_ROOT="$root"
  assert_eq "A2 乾淨 root → none" none "$(detect_init)"
  mkdir -p "$root/run/systemd/system"
  assert_eq "A2 run/systemd/system 存在 → systemd" systemd "$(detect_init)"
  export TSND_FORCE_NO_SYSTEMD=1
  assert_eq "A2 FORCE_NO_SYSTEMD → none" none "$(detect_init)"
  unset TSND_FORCE_NO_SYSTEMD
  rm -rf "$root"
  echo systemd > "$TSND_PROC1_COMM"
  assert_eq "A2 PID 1 是 systemd → systemd" systemd "$(detect_init)"
  unset TSND_PROC1_COMM TSND_INIT_PROBE_ROOT
}

test_detect_arch() {
  assert_eq "A3 x86_64" amd64 "$(detect_arch x86_64)"
  assert_eq "A3 aarch64" arm64 "$(detect_arch aarch64)"
  assert_eq "A3 arm64" arm64 "$(detect_arch arm64)"
  assert_eq "A3 armv7l" armv7 "$(detect_arch armv7l)"
  assert_eq "A3 i686" 386 "$(detect_arch i686)"
  assert_eq "A3 不支援輸出空" "" "$(detect_arch riscv64)"
  assert_fails "A3 不支援 rc1" detect_arch riscv64
  assert_eq "A3 預設取 uname -m" "$(detect_arch "$(uname -m)")" "$(detect_arch)"
}
