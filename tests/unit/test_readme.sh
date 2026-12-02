#!/usr/bin/env bash
# test_readme.sh — README 與實作同步:一鍵指令、命令表、環境變數、預設值
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

README="$SCRIPT_DIR/README.md"
SRC="$SCRIPT_DIR/src/tailscale-nosystemd.sh"

_readme() { cat "$README" 2>/dev/null; }

_usage_commands() { # usage() 命令表內的命令名(含「a | b」寫法的兩側)
  usage | sed -n '/^命令:/,/^環境變數/p' \
    | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^-{0,2}[a-z][a-z-]*$/ && (i == 1 || $(i - 1) == "|")) print $i }' \
    | sort -u
}

_default_of() { # TSND_X → 主腳本配置區的預設值
  awk -v k="$1" 'index($0, k "=\"${" k ":-") == 1 { sub(/^.*:-/, ""); sub(/\}"$/, ""); print; exit }' "$SRC"
}

test_readme_exists() {
  assert_file_exists "H1 README.md 存在" "$README"
}

test_readme_one_liner() {
  local c; c="$(_readme)"
  assert_contains "H1 一鍵安裝指令(curl | sudo bash)" \
    "curl -fsSL https://raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/install.sh | sudo bash" "$c"
  assert_contains "H1 一鍵安裝指令(wget 版)" \
    "wget -qO- https://raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/install.sh | sudo bash" "$c"
}

test_readme_covers_every_command() {
  local c cmd; c="$(_readme)"
  for cmd in $(_usage_commands); do
    assert_contains "H2 README 命令表含 \`$cmd" "\`$cmd" "$c"
  done
}

test_readme_covers_every_env_var() {
  local c v; c="$(_readme)"
  for v in $(usage | grep -oE 'TSND_[A-Z_]+' | sort -u); do
    assert_contains "H3 README 環境變數表含 $v" "$v" "$c"
  done
}

test_readme_defaults_match_source() {
  local c var; c="$(_readme)"
  for var in TSND_PROXY_LISTEN TSND_STATE_FILE TSND_SOCKET TSND_LOG_FILE; do
    assert_contains "H4 README 含 $var 預設值 $(_default_of "$var")" "$(_default_of "$var")" "$c"
  done
}

test_readme_userspace_notes() {
  local c; c="$(_readme)"
  assert_contains "H5 userspace-networking 降級說明" "userspace-networking" "$c"
  assert_contains "H5 userspace 代理環境變數範例" "ALL_PROXY=socks5://" "$c"
  assert_contains "H5 快速開始 up --ssh" "tailscale-nosystemd up --ssh" "$c"
}
