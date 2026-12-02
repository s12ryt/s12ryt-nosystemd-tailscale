# tailscale-nosystemd

在**沒有 systemd 的環境**(或 systemd 不是 PID 1)安裝並運行 Tailscale 的單檔案腳本,專為「Docker 裡面的 VPS」(容器型 VPS / LXC / chroot 環境)設計。

Tailscale 本體不依賴 systemd:官方靜態包只有 `tailscale` / `tailscaled` 兩個二進位,systemd unit 只是選配。本腳本直接下載靜態包、拉起 `tailscaled`、掛上開機自啟,全程冪等,可重複執行。

自動完成:靜態二進位安裝(附 sha256 驗證)、TUN 可用性探測(不可用時降級 userspace-networking)、init 偵測(systemd 真在跑就改走 `systemctl`,失敗自動回退手動模式)、開機自啟注入。

## 一鍵安裝

> **需要以 root 身份運行**:先 `su -` 或 `sudo -i` 進入 root shell,或直接照下面寫法在管線尾端加 `sudo bash`。

```bash
curl -fsSL https://raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/install.sh | sudo bash
```

或使用 `wget`:

```bash
wget -qO- https://raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/install.sh | sudo bash
```

Alpine(預設無 bash,先以 root 安裝依賴):

```sh
apk add bash curl
curl -fsSL https://raw.githubusercontent.com/s12ryt/s12ryt-nosystemd-tailscale/main/install.sh | sudo bash
```

安裝完成後登入 tailnet,並順便啟用 Tailscale SSH:

```bash
sudo tailscale-nosystemd up --ssh
```

## 支援環境

| 發行版 | 版本 | 說明 |
|---|---|---|
| Debian | 11+ | 單元測試於 WSL Debian 13 實測;CI 跑 `debian:13` |
| Ubuntu | 20.04+ | 與 Debian 同路徑(apt);CI 跑 `ubuntu:24.04` |
| Alpine | 3.18+ | 需先 `apk add bash curl`;CI 跑 `alpine:latest` |

- **有 systemd 的機器也能用**:偵測到 systemd 真的在跑(`/run/systemd/system` 存在,或 PID 1 是 systemd)時,安裝官方 unit 並改走 `systemctl enable` + `restart`;失敗自動回退手動管理模式。
- 架構:amd64 / arm64 / armv7 / 386(官方靜態包提供的全部 Linux 架構中,手邊常見的四種)。
- CentOS / RHEL 系:靜態二進位可安裝,但依賴(iproute2 / iptables)不會自動補裝。

## 手動安裝

```bash
git clone https://github.com/s12ryt/s12ryt-nosystemd-tailscale.git
cd s12ryt-nosystemd-tailscale
sudo bash src/tailscale-nosystemd.sh install
```

## 命令

安裝後主腳本位於 `/usr/local/bin/tailscale-nosystemd`:

| 命令 | 說明 | 需要 root |
|---|---|---|
| `install` | 安裝 tailscale / tailscaled 靜態二進位並啟動;systemd 可用則改走 systemctl | ✅ |
| `start` | 啟動 tailscaled(冪等;自動收養已運行的 tailscaled) | ✅ |
| `stop` | 停止 tailscaled(TERM → 15s → KILL;冪等;systemd 代管時交給 systemctl) | ✅ |
| `restart` | 重新啟動 | ✅ |
| `status` | 查詢狀態(運行中返回 0,未運行返回 1) | ❌ |
| `logs [N\|-f]` | 查看 tailscaled 日誌(預設 50 行,`-f` 跟隨) | ❌ |
| `up [參數...]` | 轉發 `tailscale up`,例:`up --ssh --hostname=node1` | ✅ |
| `doctor` | 唯讀診斷:發行版 / init / TUN / CAP_NET_ADMIN / 建議模式 | ❌ |
| `help` / `--help` | 顯示說明 | ❌ |

所有命令支援 `--quiet, -q` 靜默模式。

環境變數(前綴 `TSND_`):

```bash
TSND_VERSION=1.104.7                        # 釘版本(預設解析 pkgs.tailscale.com/stable 最新版)
TSND_FORCE_TUN_MODE=full|userspace          # 強制運行模式(跳過自動探測)
TSND_FORCE_NO_SYSTEMD=1                     # 停用 systemd 路徑,強制手動模式
TSND_FORCE_INSTALL=1                        # 強制重裝已存在的二進位
TSND_SKIP_CHECKSUM=1                        # 略過 sha256 驗證
TSND_PKG_URL=https://pkgs.tailscale.com/stable   # 套件來源
TSND_STATE_FILE=/var/lib/tailscale/tailscaled.state
TSND_SOCKET=/var/run/tailscale/tailscaled.sock
TSND_PORT=41641
TSND_PROXY_LISTEN=localhost:1055            # userspace 模式的 SOCKS5 / HTTP 代理位址
```

其他可覆寫路徑:`TSND_LOG_FILE`(預設 `/var/log/tailscale-nosystemd.log`)、`TSND_PID_FILE`(預設 `/var/run/tailscale-nosystemd.pid`)、`TSND_TAILSCALE_BIN` / `TSND_TAILSCALED_BIN`(預設 `/usr/local/bin/tailscale`、`/usr/sbin/tailscaled`)。

## 運行模式

啟動時探測 `/dev/net/tun`:節點不存在先嘗試 `mknod c 10 200`;仍不可用,或進程缺 `CAP_NET_ADMIN`,就降級:

| 模式 | 條件 | 能力 |
|---|---|---|
| `full` | TUN 裝置可開啟且有 `CAP_NET_ADMIN` | 完整功能:TCP / UDP / ICMP、exit node、subnet router |
| `userspace` | 無 TUN,或無 `CAP_NET_ADMIN` | 只經 SOCKS5 / HTTP 代理(`localhost:1055`)轉發 TCP;入站 TCP 會轉到 localhost;不支援 UDP / ICMP / exit node |

`userspace` 模式下,要走 tailnet 的程式得自行指向代理:

```bash
export ALL_PROXY=socks5://localhost:1055/ HTTP_PROXY=http://localhost:1055/
```

目前模式記錄在 pidfile 旁的 `.mode` 檔(`/var/run/tailscale-nosystemd.pid.mode`),`status` 與 `doctor` 都會顯示。安裝摘要、`doctor` 的「建議模式」也可事先確認環境會落到哪一種。

## 開機自啟

無 systemd 時自動注入(冪等,帶 `# BEGIN/END tailscale-nosystemd autostart` 標記):

- `/etc/profile.d/00-tailscale-nosystemd.sh`:首個登入 shell 時拉起 tailscaled
- `/etc/rc.local`:開機腳本(若環境支援;已有 `exit 0` 時插在其前)

## 測試

```bash
bash tests/run-tests.sh     # 單元測試(bash mini 框架;單文件逾時自動標記 TIMEOUT)
bash tests/run-tests.sh && shellcheck install.sh src/tailscale-nosystemd.sh tests/*.sh tests/unit/*.sh
```

- 單元測試覆蓋:發行版 / init / 架構偵測、TUN 探測與降級決策、pidfile 生命週期(含 systemd 代管)、自啟注入冪等、靜態包安裝(`file://` fixture)、unit 改寫、CLI 行為、一鍵安裝入口、README 與 `usage` 同步。
- GitHub Actions 在 `debian:13` / `ubuntu:24.04` / `alpine:latest` 三個容器跑單元測試與 shellcheck。

## 已知限制

- 單元測試以 stub 模擬「systemd 非 PID 1」,手動模式尚未在真實無 systemd 的容器實機驗證;遇到問題請附 `tailscale-nosystemd doctor` 輸出。
- `rc.local` 自啟依賴容器內存在 init 進程;純 `profile.d` 注入在無 init 容器仍有效(首個登入時啟動)。
- userspace 模式不支援 UDP / ICMP。需要完整網路協議的項目,請讓宿主開放 `/dev/net/tun` 與 `CAP_NET_ADMIN`。
- `doctor` 以一般用戶執行時,`CAP_NET_ADMIN` 讀的是當前進程的能力;請以 `sudo` 執行才會反映 tailscaled 的實際環境。
