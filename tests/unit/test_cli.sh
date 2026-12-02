#!/usr/bin/env bash
# test_cli.sh — usage / root 檢查 / do_up / do_logs
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

T="$(t_tmpdir)"

test_usage() {
  local out rc=0
  out="$(usage)" || rc=$?
  assert_eq "F1 usage rc0" 0 "$rc"
  assert_contains "F1 usage 列出 install" "install" "$out"
  assert_contains "F1 usage 列出 start" "start" "$out"
  out="$(main --help)" || rc=$?
  assert_eq "F1 --help rc0" 0 "$rc"
  assert_contains "F1 --help 列出 doctor" "doctor" "$out"
  if main no-such-command >/dev/null 2>&1; then
    _t_assert; _t_fail "F1 未知命令應 rc≠0"
  else
    _t_assert; _t_pass
  fi
  out="$(main -q help)" || rc=$?
  assert_eq "F1 -q help rc0" 0 "$rc"
}

test_require_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    assert_ok "root 下 require_root 通過" require_root
    return
  fi
  local out rc=0
  out="$(require_root 2>&1)" || rc=$?
  assert_eq "F2 非 root → rc1" 1 "$rc"
  assert_contains "F2 提示需要 root" "root" "$out"
}

test_install_requires_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    echo "  (以 root 運行,跳過非 root 檢查)" >&2
    _t_assert; _t_pass
    return
  fi
  local out rc=0
  out="$(main install 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "F2 非 root install 應 rc≠0"
  fi
  assert_contains "F2 非 root install 提示 root" "root" "$out"
}

_setup_cli_env() {
  export TSND_TAILSCALED_BIN="$T/fake-tailscaled" TSND_TAILSCALE_BIN="$T/fake-tailscale"
  export TSND_PID_FILE="$T/cli.pid" TSND_LOG_FILE="$T/cli.log" TSND_STATE_FILE="$T/cli.state" TSND_SOCKET="$T/cli.sock"
  rm -f "$TSND_LOG_FILE"
  # 假 daemon 不建 socket;以「已寫出 started 行」為就緒,斷言日誌時才不會與背景進程賽跑
  export TSND_READY_PROBE="grep -q 'fake-tailscaled started' \"$TSND_LOG_FILE\""
  cat > "$TSND_TAILSCALED_BIN" <<'EOF'
#!/usr/bin/env bash
echo "fake-tailscaled started $*"
exec tail -f /dev/null
EOF
  printf '#!/usr/bin/env bash\necho "tailscale $*"\n' > "$TSND_TAILSCALE_BIN"
  chmod +x "$TSND_TAILSCALED_BIN" "$TSND_TAILSCALE_BIN"
}

test_do_up() {
  _setup_cli_env
  rm -f "$TSND_PID_FILE"
  local out rc=0
  out="$(do_up --ssh --hostname=node1)" || rc=$?
  assert_eq "F4 do_up rc0" 0 "$rc"
  assert_contains "F4 未運行先 start" "fake-tailscaled started --state=$TSND_STATE_FILE" "$(cat "$TSND_LOG_FILE")"
  assert_contains "F4 轉發 tailscale up 與 socket" "--socket=$TSND_SOCKET up --ssh --hostname=node1" "$out"
  do_stop >/dev/null 2>&1
}

test_do_up_start_failure() {
  _setup_cli_env
  rm -f "$TSND_PID_FILE"
  export TSND_TAILSCALED_BIN="$T/no-such-tailscaled"
  local rc=0
  do_up >/dev/null 2>&1 || rc=$?
  assert_eq "F4 daemon 啟動失敗 → rc1" 1 "$rc"
}

test_do_logs() {
  _setup_cli_env
  rm -f "$TSND_LOG_FILE"
  local rc=0
  ( do_logs ) >/dev/null 2>&1 || rc=$?
  assert_eq "無日誌 → die rc1" 1 "$rc"
  printf 'l1\nl2\nl3\n' > "$TSND_LOG_FILE"
  assert_eq "do_logs 預設全部" "l1 l2 l3" "$(do_logs | tr '\n' ' ' | sed 's/ $//')"
  assert_eq "do_logs 1 → 最後一行" "l3" "$(do_logs 1)"
}
