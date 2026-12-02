#!/usr/bin/env bash
# test_install.sh — 靜態套件安裝、sha256 驗證、systemd unit、依賴與 do_install 流程
# SC2317/SC2329:測試以函數 stub 覆寫外部指令(detect_init/systemctl/apt-get…),屬間接呼叫
# SC2218:測試末尾重新 source 主腳本還原覆寫,靜態分析會誤判成「定義在呼叫之後」
# shellcheck disable=SC1091,SC2317,SC2329,SC2218
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

T="$(t_tmpdir)"

# 假套件:檔名/目錄結構/sha256 檔比照 pkgs.tailscale.com
_make_fixture() {
  local x="$T/x/tailscale_1.2.3_amd64"
  rm -rf "${T:?}/x" "${T:?}/tailscale_1.2.3_amd64.tgz" "${T:?}/tailscale_1.2.3_amd64.tgz.sha256"
  mkdir -p "$x/systemd"
  printf '#!/usr/bin/env bash\necho 1.2.3\n' > "$x/tailscale"
  cat > "$x/tailscaled" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "1.2.3"; exit 0; fi
echo "fake-tailscaled started $*"
exec tail -f /dev/null
EOF
  chmod +x "$x/tailscale" "$x/tailscaled"
  cat > "$x/systemd/tailscaled.service" <<'EOF'
[Unit]
Description=Tailscale node agent

[Service]
EnvironmentFile=/etc/default/tailscaled
ExecStart=/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock --port=${PORT} $FLAGS
ExecStopPost=/usr/sbin/tailscaled --cleanup
Type=notify

[Install]
WantedBy=multi-user.target
EOF
  printf '# Defaults for tailscaled\nPORT=41641\n' > "$x/systemd/tailscaled.defaults"
  printf '[Unit]\nDescription=Tailscale online\n' > "$x/systemd/tailscale-online.target"
  tar -czf "$T/tailscale_1.2.3_amd64.tgz" -C "$T/x" .
  sha256sum "$T/tailscale_1.2.3_amd64.tgz" | awk '{print $1}' > "$T/tailscale_1.2.3_amd64.tgz.sha256"
  cat > "$T/index.html" <<'EOF'
<html><body>
<a href="tailscale_1.2.3_amd64.tgz">tailscale_1.2.3_amd64.tgz</a>
<a href="tailscale_1.2.3_arm64.tgz">tailscale_1.2.3_arm64.tgz</a>
</body></html>
EOF
  : > "$T/empty.html"
}

_setup_static_env() {
  _make_fixture
  rm -rf "${T:?}/bin" "${T:?}/sbin" "${T:?}/extract"
  export TSND_PKG_URL="file://$T" TSND_VERSION=1.2.3 TSND_ARCH=amd64
  export TSND_TAILSCALE_BIN="$T/bin/tailscale" TSND_TAILSCALED_BIN="$T/sbin/tailscaled"
  export TSND_EXTRACT_DIR="$T/extract"
}

_setup_install_env() {
  _setup_static_env
  rm -rf "${T:?}/rc.local" "${T:?}/profile.d" "${T:?}/units" "${T:?}/run.pid" "${T:?}/tailscaled.log"
  export TSND_PID_FILE="$T/run.pid" TSND_LOG_FILE="$T/tailscaled.log" TSND_STATE_FILE="$T/lib/tailscaled.state"
  # 假 daemon 不建 socket;以「已寫出 started 行」為就緒,斷言日誌時才不會與背景進程賽跑
  export TSND_SOCKET="$T/run/tailscaled.sock" TSND_READY_TIMEOUT=5
  export TSND_READY_PROBE="grep -q 'fake-tailscaled started' \"$TSND_LOG_FILE\""
  export TSND_RC_LOCAL="$T/rc.local" TSND_PROFILE_DIR="$T/profile.d" TSND_BIN_PATH="$T/bin/tailscale-nosystemd"
  export TSND_UNIT_DIR="$T/units" TSND_DEFAULTS_FILE="$T/tailscaled.default"
  printf 'ID=debian\n' > "$T/os-release"
  export TSND_OS_RELEASE="$T/os-release"
  ensure_deps() { return 0; }
  require_root() { return 0; }
}

test_latest_version() {
  _make_fixture
  assert_eq "E1 自索引解析版本" 1.2.3 "$(latest_version "file://$T/index.html")"
  assert_eq "E1 無相符 → 空" "" "$(latest_version "file://$T/empty.html")"
}

test_verify_sha256() {
  _make_fixture
  local pkg="$T/tailscale_1.2.3_amd64.tgz" out rc=0
  assert_ok "E2 sha256 相符" verify_sha256 "$pkg" "file://$pkg.sha256"
  printf '%064d\n' 0 | tr '0' 'a' > "$T/bad.sha256"
  assert_fails "E2 sha256 不符 → rc1" verify_sha256 "$pkg" "file://$T/bad.sha256"
  out="$(verify_sha256 "$pkg" "file://$T/nope.sha256" 2>&1)" || rc=$?
  assert_eq "E2 .sha256 取不到 → rc0" 0 "$rc"
  assert_contains "E2 .sha256 取不到 → 警告略過" "略過" "$out"
}

test_install_tailscale_static() {
  _setup_static_env
  unset TSND_FORCE_INSTALL TSND_SKIP_CHECKSUM
  assert_ok "E3 安裝靜態套件" install_tailscale_static
  assert_file_exists "E3 tailscale" "$TSND_TAILSCALE_BIN"
  assert_file_exists "E3 tailscaled" "$TSND_TAILSCALED_BIN"
  assert_eq "E3 tailscale 權限 755" 755 "$(stat -c %a "$TSND_TAILSCALE_BIN")"
  assert_eq "E3 tailscaled 權限 755" 755 "$(stat -c %a "$TSND_TAILSCALED_BIN")"
  assert_eq "E3 套件目錄輸出供 unit 安裝" "$TSND_EXTRACT_DIR/tailscale_1.2.3_amd64" "$TSND_PKG_DIR"
  rm -f "$T/tailscale_1.2.3_amd64.tgz"
  local out
  out="$(install_tailscale_static 2>&1)"
  assert_contains "E3 已安裝 → 跳過" "跳過" "$out"
  export TSND_FORCE_INSTALL=1
  assert_fails "E3 FORCE_INSTALL 且套件缺失 → 失敗" install_tailscale_static
  unset TSND_FORCE_INSTALL
}

test_install_tailscale_static_checksum() {
  _setup_static_env
  unset TSND_FORCE_INSTALL TSND_SKIP_CHECKSUM
  printf '%064d\n' 0 | tr '0' 'a' > "$T/tailscale_1.2.3_amd64.tgz.sha256"
  assert_fails "E3 sha256 不符 → 拒絕安裝" install_tailscale_static
  if [[ -e "$TSND_TAILSCALED_BIN" ]]; then
    _t_assert; _t_fail "E3 驗證失敗時不應安裝二進位"
  else
    _t_assert; _t_pass
  fi
  export TSND_SKIP_CHECKSUM=1
  assert_ok "E3 SKIP_CHECKSUM → 略過驗證" install_tailscale_static
  unset TSND_SKIP_CHECKSUM
}

test_install_systemd_unit() {
  _make_fixture
  export TSND_UNIT_DIR="$T/units" TSND_DEFAULTS_FILE="$T/tailscaled.default"
  export TSND_TAILSCALED_BIN="$T/sbin/tailscaled" TSND_SOCKET="$T/run/tailscaled.sock" TSND_STATE_FILE="$T/lib/tailscaled.state"
  assert_ok "E4 安裝 unit" install_systemd_unit "$T/x/tailscale_1.2.3_amd64"
  local unit="$TSND_UNIT_DIR/tailscaled.service" content
  assert_file_exists "E4 tailscaled.service" "$unit"
  assert_file_exists "E4 target 一併安裝" "$TSND_UNIT_DIR/tailscale-online.target"
  content="$(cat "$unit")"
  assert_contains "E4 ExecStart 路徑/socket/state 改寫" "ExecStart=$TSND_TAILSCALED_BIN --state=$TSND_STATE_FILE --socket=$TSND_SOCKET --port=\${PORT} \$FLAGS" "$content"
  assert_contains "E4 ExecStopPost 路徑改寫" "ExecStopPost=$TSND_TAILSCALED_BIN --cleanup" "$content"
  assert_file_exists "E4 defaults" "$TSND_DEFAULTS_FILE"
  assert_contains "E4 defaults 內容" "PORT=41641" "$(cat "$TSND_DEFAULTS_FILE")"
  printf 'PORT=99999\n' > "$TSND_DEFAULTS_FILE"
  install_systemd_unit "$T/x/tailscale_1.2.3_amd64" >/dev/null 2>&1
  assert_contains "E4 defaults 已存在不覆寫" "PORT=99999" "$(cat "$TSND_DEFAULTS_FILE")"
  assert_fails "E4 來源目錄缺失 → rc1" install_systemd_unit "$T/no-such-dir"
}

test_do_install_init_none() {
  _setup_install_env
  export TSND_FORCE_NO_SYSTEMD=1
  assert_ok "E5 init=none → do_install 成功" do_install
  assert_ok "E5 手動模式已啟動" is_running
  assert_file_exists "E5 rc.local 自啟" "$TSND_RC_LOCAL"
  assert_file_exists "E5 profile.d 自啟" "$TSND_PROFILE_DIR/00-tailscale-nosystemd.sh"
  assert_file_exists "E5 主腳本已複製" "$TSND_BIN_PATH"
  if [[ -e "$TSND_EXTRACT_DIR" ]]; then
    _t_assert; _t_fail "E5 解壓目錄應清除"
  else
    _t_assert; _t_pass
  fi
  do_stop >/dev/null 2>&1
  unset TSND_FORCE_NO_SYSTEMD
}

test_do_install_systemd_ok() {
  _setup_install_env
  unset TSND_FORCE_NO_SYSTEMD
  local calls="$T/systemd-calls"
  : > "$calls"
  detect_init() { echo systemd; }
  systemctl() { echo "systemctl $*" >> "$calls"; return 0; }
  # systemd 路徑不經過本腳本的日誌,stub 的 systemctl 也不會真的啟動 → 直接視為就緒
  export TSND_READY_PROBE=true
  assert_ok "E5 systemd 路徑成功" do_install
  assert_contains "E5 daemon-reload" "systemctl daemon-reload" "$(cat "$calls")"
  assert_contains "E5 enable" "systemctl enable tailscaled" "$(cat "$calls")"
  assert_contains "E5 restart" "systemctl restart tailscaled" "$(cat "$calls")"
  assert_file_exists "E5 unit 已安裝" "$TSND_UNIT_DIR/tailscaled.service"
  if [[ -e "$TSND_RC_LOCAL" || -e "$TSND_PROFILE_DIR/00-tailscale-nosystemd.sh" ]]; then
    _t_assert; _t_fail "E5 systemd 成功時不應注入手動掛鉤"
  else
    _t_assert; _t_pass
  fi
  assert_fails "E5 不以手動 pidfile 管理" is_running
  unset -f systemctl
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
}

test_do_install_systemd_fallback() {
  _setup_install_env
  unset TSND_FORCE_NO_SYSTEMD
  local calls="$T/systemd-calls" out rc=0
  : > "$calls"
  detect_init() { echo systemd; }
  systemctl() { echo "systemctl $*" >> "$calls"; return 1; }
  out="$(do_install 2>&1)" || rc=$?
  assert_eq "E5 systemd 失敗 → 回退手動 rc0" 0 "$rc"
  assert_contains "E5 回退訊息" "手動模式" "$out"
  assert_ok "E5 回退後手動啟動" is_running
  assert_file_exists "E5 回退後 rc.local" "$TSND_RC_LOCAL"
  assert_contains "E5 停用 unit" "systemctl disable tailscaled" "$(cat "$calls")"
  do_stop >/dev/null 2>&1
  unset -f systemctl
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
}

test_missing_deps() {
  assert_eq "E6 無缺" "" "$(missing_deps bash sh)"
  assert_eq "E6 缺一" "$T/nope-a" "$(missing_deps "$T/nope-a")"
  assert_eq "E6 缺多各一行" "$T/nope-a $T/nope-b" "$(missing_deps "$T/nope-a" "$T/nope-b" bash | tr '\n' ' ' | sed 's/ $//')"
  assert_fails "E6 有缺 rc1" missing_deps "$T/nope-a"
  assert_ok "E6 無缺 rc0" missing_deps bash sh
}

test_install_pkgs() {
  local calls="$T/pkg-calls"
  : > "$calls"
  printf 'ID=debian\n' > "$T/os-release"
  export TSND_OS_RELEASE="$T/os-release"
  apt-get() { echo "apt-get $*" >> "$calls"; return 0; }
  assert_ok "E6 debian → apt-get" install_pkgs iproute2 iptables
  assert_contains "E6 apt-get install 參數" "apt-get install -y -qq iproute2 iptables" "$(cat "$calls")"
  unset -f apt-get
  printf 'ID=alpine\n' > "$T/os-release"
  apk() { echo "apk $*" >> "$calls"; return 0; }
  assert_ok "E6 alpine → apk" install_pkgs iproute2
  assert_contains "E6 apk add 參數" "apk add --no-cache iproute2" "$(cat "$calls")"
  unset -f apk
  printf 'ID=centos\nID_LIKE=rhel\n' > "$T/os-release"
  assert_fails "E6 不支援發行版 → rc1" install_pkgs foo
  export TSND_OS_RELEASE=/etc/os-release
}

test_ensure_deps() {
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
  local calls="$T/dep-calls"
  : > "$calls"
  install_pkgs() { echo "install_pkgs $*" >> "$calls"; return 0; }
  has_ca_certs() { return 1; }
  assert_fails "E6 裝完仍缺 → rc1" ensure_deps
  assert_contains "E6 補裝 ca-certificates" "ca-certificates" "$(cat "$calls")"
  : > "$calls"
  has_ca_certs() { return 0; }
  missing_deps() { return 0; }
  assert_ok "E6 無缺 → rc0 不安裝" ensure_deps
  assert_eq "E6 無缺時不呼叫 install_pkgs" "" "$(cat "$calls")"
  source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"
}
