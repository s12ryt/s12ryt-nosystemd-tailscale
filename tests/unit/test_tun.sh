#!/usr/bin/env bash
# test_tun.sh — TUN 能力偵測與 tailscaled 參數組裝
# SC2317/SC2329:測試以函數 stub 覆寫外部指令(has_cap_net_admin/probe_tun/mknod),屬間接呼叫
# SC2218:_restore 重新 source 主腳本還原覆寫,靜態分析會誤判成「定義在呼叫之後」
# shellcheck disable=SC1091,SC2317,SC2329,SC2218
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

T="$(t_tmpdir)"

_setup_proc() { # content
  printf '%b' "$1" > "$T/proc-status"
  export TSND_PROC_STATUS="$T/proc-status"
}

# 還原主腳本函數、解除外部指令遮蔽與鉤子變數
_restore() {
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
  unset -f mkdir mknod chmod 2>/dev/null || true
  export TSND_PROC_STATUS=/proc/self/status TSND_TUN_DEV=/dev/net/tun
}

test_proc_status_field() {
  _setup_proc 'Name:\tbash\nCapEff:\t0000000000003000\n'
  assert_eq "B1 proc_status_field CapEff" 0000000000003000 "$(proc_status_field CapEff)"
  assert_eq "B1 proc_status_field 不存在欄位" "" "$(proc_status_field Nope)"
  _restore
}

test_has_cap_net_admin() {
  _setup_proc 'CapEff:\t0000000000001000\n'
  assert_ok "B1 CapEff 僅 NET_ADMIN" has_cap_net_admin
  _setup_proc 'CapEff:\t0000000000003000\n'
  assert_ok "B1 CapEff 含 NET_ADMIN" has_cap_net_admin
  _setup_proc 'CapEff:\t0000000000000000\n'
  assert_fails "B1 CapEff 全 0" has_cap_net_admin
  _setup_proc 'Name:\tbash\n'
  assert_fails "B1 無 CapEff 欄位" has_cap_net_admin
  _restore
}

test_probe_tun() {
  export TSND_TUN_DEV=/dev/null
  has_cap_net_admin() { return 0; }
  assert_ok "B2 char 裝置 + CAP → 可用" probe_tun
  has_cap_net_admin() { return 1; }
  assert_fails "B2 缺 CAP_NET_ADMIN" probe_tun
  has_cap_net_admin() { return 0; }
  export TSND_TUN_DEV="$T/dev/net/tun"
  assert_fails "B2 節點不存在" probe_tun
  if [[ -e "$TSND_TUN_DEV" ]]; then
    _t_assert; _t_fail "B2 probe_tun 不應建立節點"
  else
    _t_assert; _t_pass
  fi
  _restore
}

test_ensure_tun_dev() {
  local calls="$T/tun-calls"
  : > "$calls"
  export TSND_TUN_DEV="$T/dev/net/tun"
  mkdir() { echo "mkdir $*" >> "$calls"; }
  mknod() { echo "mknod $*" >> "$calls"; }
  chmod() { echo "chmod $*" >> "$calls"; }
  assert_ok "B3 節點缺失 → 建立" ensure_tun_dev
  assert_contains "B3 mkdir -p 父目錄" "mkdir -p $T/dev/net" "$(cat "$calls")"
  assert_contains "B3 mknod c 10 200" "mknod $T/dev/net/tun c 10 200" "$(cat "$calls")"
  : > "$calls"
  export TSND_TUN_DEV=/dev/null
  assert_ok "B3 節點已存在 → 直接成功" ensure_tun_dev
  assert_eq "B3 已存在時不呼叫任何指令" "" "$(cat "$calls")"
  export TSND_TUN_DEV="$T/dev/net/tun"
  mknod() { return 1; }
  assert_fails "B3 mknod 失敗 → rc1" ensure_tun_dev
  _restore
}

test_decide_tun_mode() {
  probe_tun() { return 0; }
  assert_eq "B4 auto 有 TUN → full" full "$(decide_tun_mode)"
  probe_tun() { return 1; }
  assert_eq "B4 auto 無 TUN → userspace" userspace "$(decide_tun_mode)"
  export TSND_FORCE_TUN_MODE=full
  assert_eq "B4 FORCE_TUN_MODE=full 優先" full "$(decide_tun_mode)"
  export TSND_FORCE_TUN_MODE=userspace
  probe_tun() { return 0; }
  assert_eq "B4 FORCE_TUN_MODE=userspace 優先" userspace "$(decide_tun_mode)"
  unset TSND_FORCE_TUN_MODE
  _restore
}

test_tailscaled_args() {
  export TSND_STATE_FILE="$T/state" TSND_SOCKET="$T/sock" TSND_PORT=41641 TSND_PROXY_LISTEN=localhost:1055
  local full userspace
  full="$(tailscaled_args full)"
  assert_contains "B5 full --state" "--state=$T/state" "$full"
  assert_contains "B5 full --socket" "--socket=$T/sock" "$full"
  assert_contains "B5 full --port" "--port=41641" "$full"
  assert_not_contains "B5 full 不含 userspace-networking" "userspace-networking" "$full"
  assert_eq "B5 full 參數數量" 3 "$(tailscaled_args full | wc -l | tr -d ' ')"
  userspace="$(tailscaled_args userspace)"
  assert_contains "B5 userspace --tun" "--tun=userspace-networking" "$userspace"
  assert_contains "B5 userspace --socks5-server" "--socks5-server=localhost:1055" "$userspace"
  assert_contains "B5 userspace --outbound-http-proxy-listen" "--outbound-http-proxy-listen=localhost:1055" "$userspace"
  assert_eq "B5 userspace 參數數量" 6 "$(tailscaled_args userspace | wc -l | tr -d ' ')"
  _restore
}
