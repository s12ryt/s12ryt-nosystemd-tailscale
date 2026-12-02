#!/usr/bin/env bash
# test_entry.sh — install.sh 一鍵入口(下載驗證 / root 檢查 / 端到端)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../install.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/install.sh"

T="$(t_tmpdir)"

_is_root() { [[ "$(id -u)" -eq 0 ]]; }

test_entry_url_default() {
  local out
  out="$(entry_url)"
  assert_contains "F5 預設入口 URL" "raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/src/tailscale-nosystemd.sh" "$out"
  out="$(TSND_ENTRY_URL=file:///x entry_url)"
  assert_eq "F5 TSND_ENTRY_URL 覆蓋" "file:///x" "$out"
}

test_download_rejects_non_bash() {
  printf '<html>not a script</html>\n' > "$T/notbash.txt"
  local out rc=0
  out="$(TSND_ENTRY_URL="file://$T/notbash.txt" download_main_script "$T/out" 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "F5 非 bash 內容應 die"
  fi
  assert_contains "F5 非 bash 錯誤訊息" "不是 bash 腳本" "$out"
}

test_download_failure() {
  local out rc=0
  out="$(TSND_ENTRY_URL="file://$T/nope" download_main_script "$T/out2" 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "F5 下載失敗應 die"
  fi
  assert_contains "F5 下載失敗訊息" "下載失敗" "$out"
}

test_download_main_script_ok() {
  TSND_ENTRY_URL="file://$SCRIPT_DIR/src/tailscale-nosystemd.sh" download_main_script "$T/main.sh"
  if [[ -s "$T/main.sh" ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "F5 應下載到非空主腳本"
  fi
  if cmp -s "$T/main.sh" "$SCRIPT_DIR/src/tailscale-nosystemd.sh"; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "F5 下載內容應與來源相同"
  fi
}

test_entry_end_to_end() {
  if ! _is_root; then
    echo "  (非 root,跳過 root 端到端檢查)" >&2
    _t_assert; _t_pass
    return
  fi
  local out rc=0
  out="$(TSND_ENTRY_URL="file://$SCRIPT_DIR/src/tailscale-nosystemd.sh" bash "$SCRIPT_DIR/install.sh" --help 2>&1)" || rc=$?
  assert_eq "F5 入口端到端 --help rc0" 0 "$rc"
  assert_contains "F5 入口輸出主腳本用法" "install" "$out"
}

test_entry_requires_root() {
  if _is_root; then
    echo "  (以 root 運行,跳過非 root 檢查)" >&2
    _t_assert; _t_pass
    return
  fi
  local out rc=0
  out="$(bash "$SCRIPT_DIR/install.sh" --help 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "F5 非 root 執行入口應拒絕"
  fi
  assert_contains "F5 非 root 提示" "root" "$out"
}
