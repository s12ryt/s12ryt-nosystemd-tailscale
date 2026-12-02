#!/usr/bin/env bash
# test_autostart.sh — 開機自啟掛鉤注入(profile.d + rc.local)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../src/tailscale-nosystemd.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/src/tailscale-nosystemd.sh"

T="$(t_tmpdir)"

_setup_paths() {
  export TSND_RC_LOCAL="$T/rc.local"
  export TSND_PROFILE_DIR="$T/profile.d"
}
_setup_paths

test_inject_creates_rc_local() {
  inject_autostart >/dev/null 2>&1 || true
  assert_file_exists "D1 rc.local" "$TSND_RC_LOCAL"
  assert_file_exists "D1 profile.d 條目" "$TSND_PROFILE_DIR/00-tailscale-nosystemd.sh"
}

test_rc_local_has_marker_and_call() {
  local content
  content="$(cat "$TSND_RC_LOCAL")"
  assert_contains "D1 BEGIN 標記" "# BEGIN tailscale-nosystemd autostart" "$content"
  assert_contains "D1 END 標記" "# END tailscale-nosystemd autostart" "$content"
  assert_contains "D1 呼叫 start" "tailscale-nosystemd start" "$content"
}

test_inject_idempotent() {
  local first second
  inject_autostart >/dev/null 2>&1 || true
  first="$(cat "$TSND_RC_LOCAL")"
  inject_autostart >/dev/null 2>&1 || true
  second="$(cat "$TSND_RC_LOCAL")"
  assert_eq "D2 重複注入內容不變" "$first" "$second"
  assert_eq "D2 標記只出現一次" "1" "$(grep -c 'BEGIN tailscale-nosystemd autostart' "$TSND_RC_LOCAL" || true)"
}

test_inject_before_exit0() {
  rm -f "$TSND_RC_LOCAL"
  printf '#!/bin/sh\necho early\nexit 0\n' > "$TSND_RC_LOCAL"
  inject_autostart >/dev/null 2>&1 || true
  local marker_pos exit_pos
  marker_pos="$(grep -n 'BEGIN tailscale-nosystemd autostart' "$TSND_RC_LOCAL" | cut -d: -f1)"
  exit_pos="$(grep -n '^exit 0' "$TSND_RC_LOCAL" | cut -d: -f1)"
  if [[ -n "$marker_pos" && -n "$exit_pos" && "$marker_pos" -lt "$exit_pos" ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "D3 注入段應在 exit 0 之前 (marker@$marker_pos exit@$exit_pos)"
  fi
}

test_inject_appends_without_exit0() {
  rm -f "$TSND_RC_LOCAL"
  printf '#!/bin/sh\necho custom\n' > "$TSND_RC_LOCAL"
  inject_autostart >/dev/null 2>&1 || true
  local content
  content="$(cat "$TSND_RC_LOCAL")"
  assert_contains "D3 保留既有內容" "echo custom" "$content"
  assert_contains "D3 append 標記" "# BEGIN tailscale-nosystemd autostart" "$content"
}

test_rc_local_executable() {
  if [[ -x "$TSND_RC_LOCAL" ]]; then
    _t_assert; _t_pass
  else
    _t_assert; _t_fail "rc.local 應可執行: $TSND_RC_LOCAL"
  fi
}

test_profile_d_idempotent() {
  local pf="$TSND_PROFILE_DIR/00-tailscale-nosystemd.sh" first second
  inject_autostart >/dev/null 2>&1 || true
  first="$(cat "$pf")"
  inject_autostart >/dev/null 2>&1 || true
  second="$(cat "$pf")"
  assert_eq "D2 profile.d 重複注入內容不變" "$first" "$second"
  assert_eq "D2 profile.d 標記只出現一次" "1" "$(grep -c 'BEGIN tailscale-nosystemd autostart' "$pf" || true)"
}
