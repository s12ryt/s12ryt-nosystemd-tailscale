#!/usr/bin/env bash
# test_diagnostics.sh — doctor 唯讀診斷與安裝摘要
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

T="$(t_tmpdir)"

_setup_fake() {
  export TSND_TAILSCALED_BIN="$T/fake-tailscaled"
  export TSND_PID_FILE="$T/tailscaled.pid"
  export TSND_LOG_FILE="$T/tailscaled.log"
  export TSND_STATE_FILE="$T/state/tailscaled.state"
  export TSND_SOCKET="$T/run/tailscaled.sock"
  rm -f "$TSND_LOG_FILE"
  # 假 daemon 不建 socket;以「已寫出 started 行」為就緒,斷言日誌時才不會與背景進程賽跑
  export TSND_READY_PROBE="grep -q 'fake-tailscaled started' \"$TSND_LOG_FILE\""
  cat > "$TSND_TAILSCALED_BIN" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "1.2.3"; exit 0; fi
echo "fake-tailscaled started $*"
exec tail -f /dev/null
EOF
  chmod +x "$TSND_TAILSCALED_BIN"
}

test_doctor_missing_binary() {
  export TSND_TAILSCALED_BIN="$T/no-such-tailscaled"
  local rc=0
  do_doctor >/dev/null 2>&1 || rc=$?
  assert_eq "F3 tailscaled 缺失 → rc1" 1 "$rc"
}

test_doctor_output() {
  _setup_fake
  do_start >/dev/null 2>&1
  local out rc=0
  out="$(do_doctor 2>&1)" || rc=$?
  assert_eq "F3 doctor rc0" 0 "$rc"
  assert_contains "F3 顯示發行版" "發行版" "$out"
  assert_contains "F3 顯示 init" "init" "$out"
  assert_contains "F3 顯示 TUN" "TUN" "$out"
  assert_contains "F3 顯示模式" "模式" "$out"
  assert_contains "F3 顯示運行中" "運行中" "$out"
  do_stop >/dev/null 2>&1
}

test_print_summary() {
  _setup_fake
  do_start >/dev/null 2>&1
  local out rc=0
  out="$(print_summary debian "rc.local+profile.d")" || rc=$?
  assert_eq "F3 print_summary rc0" 0 "$rc"
  assert_contains "F3 安裝摘要標題" "安裝摘要" "$out"
  assert_contains "F3 顯示發行版" "debian" "$out"
  assert_contains "F3 自啟方式" "rc.local+profile.d" "$out"
  assert_contains "F3 下一步" "下一步" "$out"
  echo userspace > "$TSND_PID_FILE.mode"
  out="$(print_summary debian "rc.local+profile.d")"
  assert_contains "F3 userspace 模式標示" "userspace" "$out"
  assert_contains "F3 代理位址" "localhost:1055" "$out"
  do_stop >/dev/null 2>&1
}
