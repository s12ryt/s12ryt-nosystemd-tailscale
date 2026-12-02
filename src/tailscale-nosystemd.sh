#!/usr/bin/env bash
# tailscale-nosystemd — 在沒有 systemd(或 systemd 不是 PID 1)的環境安裝並運行 Tailscale
#
# 專為「容器型 VPS」/ LXC / chroot 設計:直接拉起 tailscaled 並掛上開機自啟,完全繞過 systemctl。
# 偵測到 systemd 真的在跑時改走 systemctl,失敗自動回退手動模式。
# 沒有 TUN 裝置時降級為 userspace-networking(SOCKS5/HTTP 代理),不支援 UDP/ICMP/exit node。
#
# 用法:
#   curl -fsSL https://raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/install.sh | sudo bash
#   sudo tailscale-nosystemd up --ssh          # 登入 tailnet 並啟用 Tailscale SSH
#   tailscale-nosystemd status | logs | doctor
#   可覆寫配置皆為環境變數 TSND_*(見 usage)
#
# 功能索引(行號):
#   ① 偵測      detect_distro 067 detect_init 085 detect_arch 092 proc_status_field 102
#               has_cap_net_admin 106 probe_tun 113 ensure_tun_dev 119 decide_tun_mode 125
#               tailscaled_args 132
#   ② 安裝      fetch 140 latest_version 151 verify_sha256 155 missing_deps 163 has_ca_certs 171
#               install_pkgs 173 ensure_deps 186 install_tailscale_static 202 install_systemd_unit 233
#               require_root 252 install_self 257
#   ③ 生命週期  pid_alive 267 is_running 272 wait_daemon_ready 280 systemd_owns_daemon 291
#               adopt_existing_daemon 297 do_start 306 do_stop 334 do_restart 354 do_status 360
#               do_logs 372 do_up 379
#   ④ 自啟      render_autostart_snippet 385 inject_autostart 392
#   ⑤ 診斷/CLI  tailscaled_version 413 install_via_systemd 415 do_install 426 print_summary 450
#               do_doctor 483 usage 513 main 539
# detect_arch/latest_version 的位置參數為選填(測試才傳入),腳本內呼叫皆用預設值
# shellcheck disable=SC2119,SC2120
set -u

# 可覆寫配置(環境變數前綴 TSND_*)
TSND_PID_FILE="${TSND_PID_FILE:-/var/run/tailscale-nosystemd.pid}"   # 旁附 .mode 記錄 full|userspace|unknown
TSND_LOG_FILE="${TSND_LOG_FILE:-/var/log/tailscale-nosystemd.log}"
TSND_STATE_FILE="${TSND_STATE_FILE:-/var/lib/tailscale/tailscaled.state}"
TSND_SOCKET="${TSND_SOCKET:-/var/run/tailscale/tailscaled.sock}"
TSND_PORT="${TSND_PORT:-41641}"
TSND_PROXY_LISTEN="${TSND_PROXY_LISTEN:-localhost:1055}"
TSND_READY_TIMEOUT="${TSND_READY_TIMEOUT:-20}"
TSND_SYSTEMD_WAIT="${TSND_SYSTEMD_WAIT:-8}"
TSND_READY_PROBE="${TSND_READY_PROBE:-[[ -S \"$TSND_SOCKET\" ]]}"
TSND_TAILSCALE_BIN="${TSND_TAILSCALE_BIN:-/usr/local/bin/tailscale}"
TSND_TAILSCALED_BIN="${TSND_TAILSCALED_BIN:-/usr/sbin/tailscaled}"
TSND_BIN_PATH="${TSND_BIN_PATH:-/usr/local/bin/tailscale-nosystemd}"
TSND_UNIT_DIR="${TSND_UNIT_DIR:-/etc/systemd/system}"
TSND_DEFAULTS_FILE="${TSND_DEFAULTS_FILE:-/etc/default/tailscaled}"
TSND_EXTRACT_DIR="${TSND_EXTRACT_DIR:-/tmp/tailscale-nosystemd.extract}"
TSND_PKG_URL="${TSND_PKG_URL:-https://pkgs.tailscale.com/stable}"
TSND_RC_LOCAL="${TSND_RC_LOCAL:-/etc/rc.local}"
TSND_PROFILE_DIR="${TSND_PROFILE_DIR:-/etc/profile.d}"
TSND_OS_RELEASE="${TSND_OS_RELEASE:-/etc/os-release}"
TSND_PROC_STATUS="${TSND_PROC_STATUS:-/proc/self/status}"
TSND_PROC1_COMM="${TSND_PROC1_COMM:-/proc/1/comm}"
TSND_TUN_DEV="${TSND_TUN_DEV:-/dev/net/tun}"
TSND_CA_FILE="${TSND_CA_FILE:-/etc/ssl/certs/ca-certificates.crt}"
# 未設即關的選項:TSND_VERSION(釘版本) TSND_ARCH(釘架構) TSND_SKIP_CHECKSUM TSND_FORCE_INSTALL
#   TSND_FORCE_NO_SYSTEMD TSND_FORCE_TUN_MODE=full|userspace TSND_INIT_PROBE_ROOT TSND_QUIET
TSND_PKG_DIR=""   # install_tailscale_static 的輸出:解壓後套件目錄,供 unit 安裝

AUTOSTART_BEGIN="# BEGIN tailscale-nosystemd autostart"
AUTOSTART_END="# END tailscale-nosystemd autostart"

log() { if [[ -z "${TSND_QUIET:-}" ]]; then printf '[tailscale-nosystemd] %s\n' "$*"; fi; }
warn() { printf '[tailscale-nosystemd] WARN: %s\n' "$*" >&2; }
die() { printf '[tailscale-nosystemd] ERROR: %s\n' "$*" >&2; exit 1; }

# ① 偵測
detect_distro() {
  local f="$TSND_OS_RELEASE" id like t
  local likes=()
  if [[ ! -r "$f" ]]; then echo unsupported; return 1; fi
  id="$(sed -n 's/^ID=//p' "$f" | head -n1 | tr -d "\"'")" || id=""
  like="$(sed -n 's/^ID_LIKE=//p' "$f" | head -n1 | tr -d "\"'")" || like=""
  read -r -a likes <<< "$like"
  for t in "$id" "${likes[@]}"; do
    case "$t" in
      debian) echo debian; return 0 ;;
      ubuntu) echo ubuntu; return 0 ;;
      alpine) echo alpine; return 0 ;;
    esac
  done
  echo unsupported
  return 1
}

detect_init() {
  if [[ -n "${TSND_FORCE_NO_SYSTEMD:-}" ]]; then echo none; return 0; fi
  if [[ -d "${TSND_INIT_PROBE_ROOT:-}/run/systemd/system" ]]; then echo systemd; return 0; fi
  if [[ "$(cat "$TSND_PROC1_COMM" 2>/dev/null || true)" == systemd ]]; then echo systemd; return 0; fi
  echo none
}

detect_arch() { # [machine]
  case "${1:-$(uname -m)}" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    armv7l|armv6l|arm) echo armv7 ;;
    i386|i686) echo 386 ;;
    *) return 1 ;;
  esac
}

proc_status_field() { # 欄位名
  awk -v k="$1" '{ sub(/:$/, "", $1); if ($1 == k) { print $2; exit } }' "$TSND_PROC_STATUS" 2>/dev/null
}

has_cap_net_admin() {
  local cap
  cap="$(proc_status_field CapEff)" || cap=""
  [[ "$cap" =~ ^[0-9a-fA-F]+$ ]] || return 1
  (( 16#$cap & 0x1000 ))
}

probe_tun() { # 唯讀:節點存在 + CAP_NET_ADMIN + 可開啟
  [[ -c "$TSND_TUN_DEV" ]] || return 1
  has_cap_net_admin || return 1
  ( exec 3<>"$TSND_TUN_DEV" ) 2>/dev/null
}

ensure_tun_dev() {
  local dev="$TSND_TUN_DEV"
  if [[ -e "$dev" ]]; then return 0; fi
  mkdir -p "${dev%/*}" && mknod "$dev" c 10 200 && chmod 600 "$dev"
}

decide_tun_mode() {
  case "${TSND_FORCE_TUN_MODE:-}" in
    full|userspace) echo "$TSND_FORCE_TUN_MODE"; return 0 ;;
  esac
  if probe_tun; then echo full; else echo userspace; fi
}

tailscaled_args() { # 模式 full|userspace → 每行一個參數
  printf '%s\n' "--state=$TSND_STATE_FILE" "--socket=$TSND_SOCKET" "--port=$TSND_PORT"
  if [[ "$1" == userspace ]]; then
    printf '%s\n' "--tun=userspace-networking" "--socks5-server=$TSND_PROXY_LISTEN" "--outbound-http-proxy-listen=$TSND_PROXY_LISTEN"
  fi
}

# ② 安裝
fetch() { # url [dest]
  if command -v curl >/dev/null 2>&1; then
    if [[ -n "${2:-}" ]]; then curl -fsSL "$1" -o "$2"; else curl -fsSL "$1"; fi
  elif command -v wget >/dev/null 2>&1; then
    if [[ -n "${2:-}" ]]; then wget -qO "$2" "$1"; else wget -qO- "$1"; fi
  else
    warn "需要 curl 或 wget 才能下載"
    return 1
  fi
}

latest_version() { # [索引 URL]
  fetch "${1:-${TSND_PKG_URL%/}/}" | sed -nE 's@.*tailscale_([0-9][0-9.]*)_amd64\.tgz.*@\1@p' | head -n1
}

verify_sha256() { # 檔案 sha256_url
  local expected actual
  expected="$(fetch "$2" 2>/dev/null | awk '{print tolower($1)}' | head -n1)" || expected=""
  if [[ -z "$expected" ]]; then warn "無法取得 $2,略過 sha256 驗證"; return 0; fi
  actual="$(sha256sum "$1" | awk '{print $1}')" || return 1
  [[ "$actual" == "$expected" ]]
}

missing_deps() { # 指令... → 缺者各一行,有缺 rc1
  local c rc=0
  for c in "$@"; do
    if ! command -v "$c" >/dev/null 2>&1; then echo "$c"; rc=1; fi
  done
  return "$rc"
}

has_ca_certs() { [[ -e "$TSND_CA_FILE" ]]; }

install_pkgs() { # 套件...
  local d
  d="$(detect_distro)" || d=""
  case "$d" in
    debian|ubuntu)
      apt-get update -qq >/dev/null 2>&1 || true
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
      ;;
    alpine) apk add --no-cache "$@" ;;
    *) warn "不支援的發行版,無法自動安裝: $*"; return 1 ;;
  esac
}

ensure_deps() {
  local pkgs=() still=()
  if ! missing_deps ip >/dev/null; then pkgs+=(iproute2); fi
  if ! missing_deps iptables >/dev/null; then pkgs+=(iptables); fi
  if ! has_ca_certs; then pkgs+=(ca-certificates); fi
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then pkgs+=(curl); fi
  if (( ${#pkgs[@]} == 0 )); then return 0; fi
  log "安裝依賴: ${pkgs[*]}"
  install_pkgs "${pkgs[@]}" || return 1
  if ! missing_deps ip >/dev/null; then still+=(ip); fi
  if ! missing_deps iptables >/dev/null; then still+=(iptables); fi
  if ! has_ca_certs; then still+=(ca-certificates); fi
  if (( ${#still[@]} > 0 )); then warn "依賴仍缺: ${still[*]},請手動安裝"; return 1; fi
  return 0
}

install_tailscale_static() {
  if [[ -x "$TSND_TAILSCALE_BIN" && -x "$TSND_TAILSCALED_BIN" && -z "${TSND_FORCE_INSTALL:-}" ]]; then
    log "tailscale 已安裝,跳過(TSND_FORCE_INSTALL=1 可重裝)"
    return 0
  fi
  local ver="${TSND_VERSION:-}" arch="${TSND_ARCH:-}" url dir
  if [[ -z "$ver" ]]; then ver="$(latest_version)" || ver=""; fi
  if [[ -z "$ver" ]]; then warn "無法解析最新版本(可設 TSND_VERSION 釘版本)"; return 1; fi
  if [[ -z "$arch" ]]; then arch="$(detect_arch)" || return 1; fi
  url="${TSND_PKG_URL%/}/tailscale_${ver}_${arch}.tgz"
  dir="$TSND_EXTRACT_DIR/tailscale_${ver}_${arch}"
  log "下載 $url"
  rm -rf "$TSND_EXTRACT_DIR"
  mkdir -p "$TSND_EXTRACT_DIR" || return 1
  if ! fetch "$url" "$TSND_EXTRACT_DIR/pkg.tgz"; then warn "下載失敗: $url"; return 1; fi
  if [[ -z "${TSND_SKIP_CHECKSUM:-}" ]]; then
    if ! verify_sha256 "$TSND_EXTRACT_DIR/pkg.tgz" "$url.sha256"; then
      warn "sha256 驗證失敗,拒絕安裝"
      rm -rf "$TSND_EXTRACT_DIR"
      return 1
    fi
  fi
  tar -xzf "$TSND_EXTRACT_DIR/pkg.tgz" -C "$TSND_EXTRACT_DIR" || return 1
  if [[ ! -f "$dir/tailscale" || ! -f "$dir/tailscaled" ]]; then warn "套件內容不符預期: $dir"; return 1; fi
  mkdir -p "${TSND_TAILSCALE_BIN%/*}" "${TSND_TAILSCALED_BIN%/*}" || return 1
  if ! cp "$dir/tailscale" "$TSND_TAILSCALE_BIN" || ! cp "$dir/tailscaled" "$TSND_TAILSCALED_BIN"; then return 1; fi
  chmod 0755 "$TSND_TAILSCALE_BIN" "$TSND_TAILSCALED_BIN" || return 1
  TSND_PKG_DIR="$dir"
  log "已安裝 tailscale $ver → $TSND_TAILSCALE_BIN / $TSND_TAILSCALED_BIN"
}

install_systemd_unit() { # 解壓後套件目錄
  local src="${1:-}/systemd" f
  if [[ ! -d "$src" ]]; then warn "找不到 systemd unit 來源: $src"; return 1; fi
  mkdir -p "$TSND_UNIT_DIR" || return 1
  for f in "$src"/*.service "$src"/*.target; do
    [[ -f "$f" ]] || continue
    sed -e "s|^ExecStart=[^ ]*tailscaled|ExecStart=$TSND_TAILSCALED_BIN|" \
        -e "s|^ExecStopPost=[^ ]*tailscaled|ExecStopPost=$TSND_TAILSCALED_BIN|" \
        -e "s|--socket=[^ ]*|--socket=$TSND_SOCKET|" \
        -e "s|--state=[^ ]*|--state=$TSND_STATE_FILE|" \
        "$f" > "$TSND_UNIT_DIR/$(basename "$f")" || return 1
  done
  if [[ ! -f "$TSND_DEFAULTS_FILE" && -f "$src/tailscaled.defaults" ]]; then
    mkdir -p "${TSND_DEFAULTS_FILE%/*}" || return 1
    cp "$src/tailscaled.defaults" "$TSND_DEFAULTS_FILE" || return 1
  fi
  return 0
}

require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then warn "此命令需要 root(請以 sudo 執行)"; return 1; fi
  return 0
}

install_self() {
  local src="${BASH_SOURCE[0]:-}"
  if [[ ! -f "$src" ]] || cmp -s "$src" "$TSND_BIN_PATH"; then return 0; fi
  if ! mkdir -p "${TSND_BIN_PATH%/*}" || ! cp "$src" "$TSND_BIN_PATH" || ! chmod +x "$TSND_BIN_PATH"; then
    warn "無法安裝 $TSND_BIN_PATH"
    return 1
  fi
}

# ③ 生命週期
pid_alive() { # 進程存在且非 zombie(容器內 PID 1 不一定收屍)
  kill -0 "$1" 2>/dev/null || return 1
  [[ "$(awk '{ sub(/^.*\) /, ""); print $1 }' "/proc/$1/stat" 2>/dev/null || true)" != Z ]]
}

is_running() {
  local pid
  [[ -f "$TSND_PID_FILE" ]] || return 1
  pid="$(cat "$TSND_PID_FILE" 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  pid_alive "$pid"
}

wait_daemon_ready() {
  local i=0
  while (( i < ${TSND_READY_TIMEOUT:-20} * 2 )); do
    if bash -c "$TSND_READY_PROBE" >/dev/null 2>&1; then return 0; fi
    if [[ -f "$TSND_PID_FILE" ]] && ! is_running; then return 1; fi
    sleep 0.5
    i=$(( i + 1 ))
  done
  return 1
}

systemd_owns_daemon() {
  [[ "$(detect_init)" == systemd ]] || return 1
  command -v systemctl >/dev/null 2>&1 || return 1
  systemctl is-active --quiet tailscaled 2>/dev/null
}

adopt_existing_daemon() {
  local pid
  command -v pgrep >/dev/null 2>&1 || return 1
  pid="$(pgrep -xo tailscaled 2>/dev/null)" || return 1
  printf '%s\n' "$pid" > "$TSND_PID_FILE" || return 1
  printf '%s\n' unknown > "$TSND_PID_FILE.mode" || return 1
  log "已收養既有 tailscaled(pid=$pid)"
}

do_start() {
  local pid mode args=()
  if is_running; then log "tailscaled 已在運行(pid=$(cat "$TSND_PID_FILE"))"; return 0; fi
  if systemd_owns_daemon; then log "tailscaled 由 systemd 管理,不重複啟動"; return 0; fi
  if [[ ! -x "$TSND_TAILSCALED_BIN" ]]; then warn "找不到 $TSND_TAILSCALED_BIN,請先執行 install"; return 1; fi
  ensure_tun_dev || true
  if ! mkdir -p "$(dirname -- "$TSND_PID_FILE")" "$(dirname -- "$TSND_LOG_FILE")" "$(dirname -- "$TSND_STATE_FILE")" "$(dirname -- "$TSND_SOCKET")" 2>/dev/null; then
    warn "無法建立執行期目錄(需要 root?)"
    return 1
  fi
  if adopt_existing_daemon; then return 0; fi
  mode="$(decide_tun_mode)"
  if [[ "$mode" == userspace ]]; then
    warn "無可用 TUN,以 userspace-networking 降級:僅提供 SOCKS5/HTTP 代理($TSND_PROXY_LISTEN),不支援 UDP/ICMP/exit node"
  fi
  rm -f "$TSND_SOCKET"
  mapfile -t args < <(tailscaled_args "$mode")
  nohup "$TSND_TAILSCALED_BIN" "${args[@]}" >>"$TSND_LOG_FILE" 2>&1 &
  pid=$!
  printf '%s\n' "$pid" > "$TSND_PID_FILE"
  printf '%s\n' "$mode" > "$TSND_PID_FILE.mode"
  if wait_daemon_ready; then log "tailscaled 已啟動(pid=$pid,模式=$mode)"; return 0; fi
  if is_running; then warn "進程存活但 ${TSND_READY_TIMEOUT:-20}s 內未就緒,請檢查 $TSND_LOG_FILE"; return 1; fi
  rm -f "$TSND_PID_FILE" "$TSND_PID_FILE.mode"
  warn "tailscaled 啟動後即退出,請查看 logs"
  return 1
}

do_stop() {
  local pid i=0
  if systemd_owns_daemon; then
    log "tailscaled 由 systemd 管理:systemctl stop tailscaled"
    systemctl stop tailscaled
    return
  fi
  if [[ ! -f "$TSND_PID_FILE" ]]; then log "tailscaled 未運行"; return 0; fi
  pid="$(cat "$TSND_PID_FILE" 2>/dev/null)" || pid=""
  if [[ "$pid" =~ ^[0-9]+$ ]] && pid_alive "$pid"; then
    kill "$pid" 2>/dev/null
    sleep 0.2   # 等進程回應 TERM,也讓本 shell 回收子進程
    while pid_alive "$pid" && (( i < 30 )); do sleep 0.5; i=$(( i + 1 )); done
    if pid_alive "$pid"; then kill -9 "$pid" 2>/dev/null || true; fi
    log "已停止 tailscaled(pid=$pid)"
  fi
  rm -f "$TSND_PID_FILE" "$TSND_PID_FILE.mode"
  return 0
}

do_restart() {
  do_stop || true
  sleep 1
  do_start
}

do_status() {
  local mode
  if systemd_owns_daemon; then echo "運行中(由 systemd 管理)"; return 0; fi
  if is_running; then
    mode="$(cat "$TSND_PID_FILE.mode" 2>/dev/null)" || mode="unknown"
    echo "運行中(pid=$(cat "$TSND_PID_FILE"),模式=$mode)"
    return 0
  fi
  echo "未運行"
  return 1
}

do_logs() { # [N|-f]
  local n="${1:-50}"
  if [[ ! -f "$TSND_LOG_FILE" ]]; then die "沒有日誌: $TSND_LOG_FILE"; fi
  if [[ "$n" == -f ]]; then exec tail -f "$TSND_LOG_FILE"; fi
  tail -n "$n" "$TSND_LOG_FILE"
}

do_up() { # tailscale up 參數...
  is_running || do_start || return 1
  exec "$TSND_TAILSCALE_BIN" --socket="$TSND_SOCKET" up "$@"
}

# ④ 自啟
render_autostart_snippet() {
  printf '%s\n' "$AUTOSTART_BEGIN" \
    'if command -v tailscale-nosystemd >/dev/null 2>&1; then' \
    '  tailscale-nosystemd start --quiet >/dev/null 2>&1 || true' \
    'fi' "$AUTOSTART_END"
}

inject_autostart() {
  local pf="$TSND_PROFILE_DIR/00-tailscale-nosystemd.sh" snippet
  snippet="$(render_autostart_snippet)"
  mkdir -p "$TSND_PROFILE_DIR" || return 1
  if [[ ! -f "$pf" ]] || ! grep -qF "$AUTOSTART_BEGIN" "$pf"; then
    printf '%s\n%s\n%s\n' '#!/bin/sh' "# 首個登入 shell 時拉起 tailscale(由 tailscale-nosystemd install 寫入)" "$snippet" > "$pf"
  fi
  if [[ -f "$TSND_RC_LOCAL" ]] && grep -qF "$AUTOSTART_BEGIN" "$TSND_RC_LOCAL"; then return 0; fi
  if [[ ! -f "$TSND_RC_LOCAL" ]]; then
    printf '%s\n%s\nexit 0\n' '#!/bin/sh' "$snippet" > "$TSND_RC_LOCAL"
  elif grep -q '^exit 0' "$TSND_RC_LOCAL"; then
    if ! awk -v s="$snippet" '!done && /^exit 0/ { print s; done = 1 } { print }' "$TSND_RC_LOCAL" > "$TSND_RC_LOCAL.tmp"; then return 1; fi
    cat "$TSND_RC_LOCAL.tmp" > "$TSND_RC_LOCAL" && rm -f "$TSND_RC_LOCAL.tmp"
  else
    printf '\n%s\n' "$snippet" >> "$TSND_RC_LOCAL"
  fi
  chmod +x "$TSND_RC_LOCAL" 2>/dev/null || true
  return 0
}

# ⑤ 診斷 / CLI
tailscaled_version() { "$TSND_TAILSCALED_BIN" --version 2>/dev/null | head -n1 || true; }

install_via_systemd() { # 解壓後套件目錄
  if [[ ! -f "$TSND_UNIT_DIR/tailscaled.service" ]]; then
    if [[ -z "${1:-}" || ! -d "${1:-}/systemd" ]]; then warn "找不到 unit 來源,改用手動模式"; return 1; fi
    install_systemd_unit "$1" || return 1
  fi
  systemctl daemon-reload >/dev/null 2>&1 || return 1
  systemctl enable tailscaled >/dev/null 2>&1 || return 1
  systemctl restart tailscaled >/dev/null 2>&1 || return 1
  TSND_READY_TIMEOUT="${TSND_SYSTEMD_WAIT:-8}" wait_daemon_ready
}

do_install() {
  local distro init
  require_root || return 1
  distro="$(detect_distro)" || distro=unknown
  init="$(detect_init)"
  log "偵測結果:發行版=$distro / init=$init / 架構=$(detect_arch 2>/dev/null || echo 未知)"
  ensure_deps || return 1
  install_tailscale_static || return 1
  install_self || return 1
  if [[ "$init" == systemd ]] && install_via_systemd "$TSND_PKG_DIR"; then
    rm -rf "$TSND_EXTRACT_DIR"
    print_summary "$distro" "systemd(unit: tailscaled)"
    return 0
  fi
  if [[ "$init" == systemd ]]; then
    warn "systemd 路徑失敗,改用手動模式"
    systemctl disable tailscaled >/dev/null 2>&1 || true
  fi
  rm -rf "$TSND_EXTRACT_DIR"
  do_start || return 1
  inject_autostart || return 1
  print_summary "$distro" "rc.local+profile.d"
}

print_summary() { # 發行版 自啟方式
  local distro="$1" method="$2" init mode="full" mode_desc="full(TUN)" state="未運行"
  init="$(detect_init)"
  if systemd_owns_daemon; then
    state="運行中(由 systemd 管理)"
  elif is_running; then
    state="運行中(pid=$(cat "$TSND_PID_FILE" 2>/dev/null || true))"
    mode="$(cat "$TSND_PID_FILE.mode" 2>/dev/null)" || mode="full"
  fi
  case "$mode" in
    userspace) mode_desc="userspace(降級,SOCKS5/HTTP 代理 $TSND_PROXY_LISTEN)" ;;
    unknown) mode_desc="unknown(收養既有進程)" ;;
  esac
  cat <<EOF
═════════ 安裝摘要 ═════════
  發行版      : $distro
  init 系統   : $init
  tailscaled  : $TSND_TAILSCALED_BIN $(tailscaled_version)
  運行模式    : $mode_desc
  daemon 狀態 : $state
  自啟配置    : $method
  狀態檔      : $TSND_STATE_FILE
  socket      : $TSND_SOCKET
  日誌        : $TSND_LOG_FILE

下一步:
  tailscale-nosystemd up --ssh   # 登入 tailnet 並啟用 Tailscale SSH
  tailscale-nosystemd status
  tailscale-nosystemd doctor
═════════════════════════════════
EOF
}

do_doctor() {
  local distro init mode rc=0
  distro="$(detect_distro)" || distro=unsupported
  init="$(detect_init)"
  echo "發行版    : $distro"
  echo "init      : $init"
  echo "用戶      : $(id -un) (uid=$(id -u))"
  echo "架構      : $(detect_arch 2>/dev/null || echo 不支援)"
  if [[ -x "$TSND_TAILSCALED_BIN" ]]; then
    echo "tailscaled: $TSND_TAILSCALED_BIN ($(tailscaled_version))"
  else
    echo "tailscaled: 未安裝($TSND_TAILSCALED_BIN)"
    rc=1
  fi
  if [[ -c "$TSND_TUN_DEV" ]]; then echo "TUN 裝置  : $TSND_TUN_DEV 存在"; else echo "TUN 裝置  : $TSND_TUN_DEV 不存在(或非 char 裝置)"; fi
  if has_cap_net_admin; then echo "CAP_NET_ADMIN: 是"; else echo "CAP_NET_ADMIN: 否"; fi
  mode="$(decide_tun_mode)"
  echo "建議模式  : $mode"
  if systemd_owns_daemon; then
    echo "daemon    : 運行中(由 systemd 管理)"
  elif is_running; then
    echo "daemon    : 運行中(pid=$(cat "$TSND_PID_FILE"),模式=$(cat "$TSND_PID_FILE.mode" 2>/dev/null || echo unknown))"
  else
    echo "daemon    : 未運行"
  fi
  echo "socket    : $TSND_SOCKET"
  echo "日誌      : $TSND_LOG_FILE"
  return "$rc"
}

usage() {
  cat <<'EOF'
tailscale-nosystemd — 在沒有 systemd(或 systemd 不是 PID 1)的環境安裝並運行 Tailscale

用法: tailscale-nosystemd [--quiet|-q] <命令>

命令:
  install              安裝 tailscale/tailscaled 靜態二進位並啟動;systemd 可用則改走 systemctl
  start | stop         啟動 / 停止 tailscaled(手動模式;stop 為 TERM → 15s → KILL)
  restart              重新啟動
  status               運行中 rc 0 / 未運行 rc 1
  logs [N|-f]          查看日誌(預設 50 行,-f 持續追蹤)
  up [參數...]         轉發 tailscale up,例:up --ssh --hostname=node1
  doctor               唯讀診斷:發行版/init/TUN/CAP_NET_ADMIN/建議模式
  help | --help        顯示本說明

環境變數(前綴 TSND_,詳見腳本頭註解):
  TSND_VERSION             釘版本(預設解析 pkgs.tailscale.com/stable 最新)
  TSND_FORCE_TUN_MODE      full|userspace,強制運行模式(預設自動偵測 TUN)
  TSND_FORCE_NO_SYSTEMD    設 1 可停用 systemd 路徑
  TSND_FORCE_INSTALL       設 1 可重裝已存在的二進位
  TSND_SKIP_CHECKSUM       設 1 可略過 sha256 驗證
  TSND_PKG_URL TSND_STATE_FILE TSND_SOCKET TSND_PORT TSND_PROXY_LISTEN  路徑/埠號覆寫
EOF
}

main() {
  while [[ "${1:-}" == -q || "${1:-}" == --quiet ]]; do export TSND_QUIET=1; shift; done
  local cmd="${1:-help}"
  shift || true
  case "$cmd" in
    -h|--help|help) usage ;;
    install) do_install ;;
    start) do_start ;;
    stop) do_stop ;;
    restart) do_restart ;;
    status) do_status ;;
    logs) do_logs "$@" ;;
    up) do_up "$@" ;;
    doctor) do_doctor ;;
    *) warn "未知命令: $cmd(用法: tailscale-nosystemd help)"; return 1 ;;
  esac
}

if [[ "${BASH_SOURCE[0]:-}" == "$0" ]]; then
  set -euo pipefail
  main "$@"
fi
