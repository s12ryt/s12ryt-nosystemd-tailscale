# run-tests-in-wsl.ps1 — 從 Windows 一鍵在 WSL Debian 跑單元測試
# 用法:powershell -File run-tests-in-wsl.ps1
$distro = "Debian"
$proj = "/mnt/f/Project/sh/s12ryt-nosystemd-tailscale"

Write-Host "== unit tests =="
wsl.exe -d $distro -- bash -lc "cd $proj && bash tests/run-tests.sh"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

exit 0
