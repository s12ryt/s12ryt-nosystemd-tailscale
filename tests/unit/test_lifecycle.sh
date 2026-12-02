#!/usr/bin/env bash
# test_lifecycle.sh — tailscaled 生命週期(start/stop/status)與 systemd 代管
# SC2317/SC2329:測試以函數 stub 覆寫外部指令(detect_init/systemctl/pgrep),屬間接呼叫
# SC2218:測試末尾重新 source 主腳本還原覆寫,靜態分析會誤判成「定義在呼叫之後」
# shellcheck disable=SC1091,SC2317,SC2329,SC2218
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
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
# 用 tail 而非 sleep 駐留:GitHub Actions 的孤兒進程清理器會終結背景 sleep 進程
exec tail -f /dev/null
EOF
  chmod +x "$TSND_TAILSCALED_BIN"
}

test_is_running_no_pidfile() {
  _setup_fake
  rm -f "$TSND_PID_FILE"
  assert_fails "C1 無 pidfile → 未運行" is_running
}

test_is_running_dead_pid() {
  _setup_fake
  echo 99999999 > "$TSND_PID_FILE"
  assert_fails "C1 死 PID → 未運行" is_running
  : > "$TSND_PID_FILE"
  assert_fails "C1 空 pidfile → 未運行" is_running
  echo abc > "$TSND_PID_FILE"
  assert_fails "C1 非數字 pidfile → 未運行" is_running
  rm -f "$TSND_PID_FILE"
}

test_do_start_and_running() {
  _setup_fake
  do_start >/dev/null 2>&1
  assert_eq "C2 do_start rc0" 0 "$?"
  assert_ok "C2 啟動後 is_running" is_running
  assert_file_exists "C2 pidfile" "$TSND_PID_FILE"
  assert_file_exists "C2 .mode 檔" "$TSND_PID_FILE.mode"
  case "$(cat "$TSND_PID_FILE.mode")" in
    full|userspace) _t_assert; _t_pass ;;
    *) _t_assert; _t_fail "C2 模式應為 full|userspace,實為 $(cat "$TSND_PID_FILE.mode")" ;;
  esac
  assert_contains "C2 日誌記錄啟動參數" "started --state=$TSND_STATE_FILE" "$(cat "$TSND_LOG_FILE")"
  do_stop >/dev/null 2>&1
}

test_do_start_idempotent() {
  _setup_fake
  do_start >/dev/null 2>&1
  local pid1 pid2
  pid1="$(cat "$TSND_PID_FILE")"
  do_start >/dev/null 2>&1
  pid2="$(cat "$TSND_PID_FILE")"
  assert_eq "C2 重複 start pid 不變" "$pid1" "$pid2"
  do_stop >/dev/null 2>&1
}

test_do_start_adopts_existing_daemon() {
  _setup_fake
  pgrep() { echo 4242; }
  do_start >/dev/null 2>&1
  assert_eq "C2 收養既有進程 pid" 4242 "$(cat "$TSND_PID_FILE")"
  assert_eq "C2 收養時模式標為 unknown" unknown "$(cat "$TSND_PID_FILE.mode")"
  rm -f "$TSND_PID_FILE" "$TSND_PID_FILE.mode"
  unset -f pgrep
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
}

test_do_stop() {
  _setup_fake
  do_start >/dev/null 2>&1
  local pid
  pid="$(cat "$TSND_PID_FILE")"
  do_stop >/dev/null 2>&1
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null
    _t_assert; _t_fail "C3 do_stop 後進程應退出"
  else
    _t_assert; _t_pass
  fi
  if [[ -e "$TSND_PID_FILE" ]]; then
    _t_assert; _t_fail "C3 pidfile 應刪除"
  else
    _t_assert; _t_pass
  fi
  if [[ -e "$TSND_PID_FILE.mode" ]]; then
    _t_assert; _t_fail "C3 .mode 應刪除"
  else
    _t_assert; _t_pass
  fi
}

test_do_stop_idempotent() {
  _setup_fake
  rm -f "$TSND_PID_FILE"
  assert_ok "C3 無 pidfile 時 do_stop rc0" do_stop
}

test_do_restart() {
  _setup_fake
  do_start >/dev/null 2>&1
  local pid1 pid2
  pid1="$(cat "$TSND_PID_FILE")"
  do_restart >/dev/null 2>&1
  pid2="$(cat "$TSND_PID_FILE")"
  if [[ -n "$pid2" && "$pid1" != "$pid2" ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "restart 後 pid 應改變 (before=$pid1 after=$pid2)"
  fi
  assert_ok "restart 後運行中" is_running
  do_stop >/dev/null 2>&1
}

test_do_status() {
  _setup_fake
  rm -f "$TSND_PID_FILE"
  local out rc=0
  out="$(do_status 2>&1)" || rc=$?
  assert_eq "C4 未運行 rc1" 1 "$rc"
  assert_contains "C4 未運行訊息" "未運行" "$out"
  do_start >/dev/null 2>&1
  rc=0
  out="$(do_status 2>&1)" || rc=$?
  assert_eq "C4 運行中 rc0" 0 "$rc"
  assert_contains "C4 運行中顯示 pid" "pid=$(cat "$TSND_PID_FILE")" "$out"
  do_stop >/dev/null 2>&1
}

test_wait_ready_timeout() {
  _setup_fake
  export TSND_READY_PROBE=false TSND_READY_TIMEOUT=1
  local rc=0 t0 t1
  t0="$(date +%s)"
  wait_daemon_ready >/dev/null 2>&1 || rc=$?
  t1="$(date +%s)"
  assert_eq "C5 探測恆失敗 → 超時 rc1" 1 "$rc"
  if (( t1 - t0 >= 1 && t1 - t0 <= 5 )); then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "C5 應在 1~5 秒內超時,實為 $((t1 - t0))s"
  fi
  do_start >/dev/null 2>&1
  assert_eq "C5 未就緒時 do_start rc1" 1 "$?"
  assert_ok "C5 未就緒但進程仍存活" is_running
  do_stop >/dev/null 2>&1
  export TSND_READY_PROBE="grep -q 'fake-tailscaled started' \"$TSND_LOG_FILE\"" TSND_READY_TIMEOUT=20
}

test_systemd_owns_daemon() {
  local calls="$T/systemd-calls"
  : > "$calls"
  detect_init() { echo systemd; }
  systemctl() { echo "systemctl $*" >> "$calls"; return 0; }
  assert_ok "C6 systemd 運行且 tailscaled active → 代管" systemd_owns_daemon
  assert_contains "C6 以 is-active 詢問" "systemctl is-active --quiet tailscaled" "$(cat "$calls")"
  systemctl() { return 1; }
  assert_fails "C6 tailscaled 非 active → 未代管" systemd_owns_daemon
  unset -f systemctl
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
}

test_lifecycle_under_systemd() {
  _setup_fake
  rm -f "$TSND_LOG_FILE" "$TSND_PID_FILE" "$TSND_PID_FILE.mode"
  local calls="$T/systemd-calls" out rc=0
  : > "$calls"
  detect_init() { echo systemd; }
  systemctl() { echo "systemctl $*" >> "$calls"; return 0; }
  out="$(do_start 2>&1)" || rc=$?
  assert_eq "C6 systemd 代管時 start rc0" 0 "$rc"
  assert_contains "C6 start 說明由 systemd 管理" "systemd" "$out"
  assert_fails "C6 start 不重複啟動(無 pidfile)" is_running
  if [[ -e "$TSND_LOG_FILE" ]]; then
    _t_assert; _t_fail "C6 不應啟動手動進程"
  else
    _t_assert; _t_pass
  fi
  do_stop >/dev/null 2>&1
  assert_contains "C6 stop 交給 systemctl" "systemctl stop tailscaled" "$(cat "$calls")"
  out="$(do_status 2>&1)" || rc=$?
  assert_eq "C6 status rc0" 0 "$rc"
  assert_contains "C6 status 回報 systemd" "systemd" "$out"
  unset -f systemctl
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
}
