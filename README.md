# Cloudflare 优选 IP（XIU2 引擎 + 地区筛选）

按地区筛选 Cloudflare 最优 IP，延迟 + 下载双指标，输出可直接复制的优选列表。

> 合并了两个项目的优点：XIU2 的测速引擎 + chitongx 的地区筛选和桌面归档，并修复了 2026-11-10 实测的下载测速 403 问题。

## 优点取自哪里

**取自 XIU2/CloudflareSpeedTest（★29,901，GPL-3.0，v2.3.5）：**
- 核心测速引擎，延迟测速准确，支持 `-httping` / `-debug` / `-cfcolo`
- 维护活跃，2026 年仍在更新

**取自 chitongx/cloudflare-ip-selector（MIT）：**
- 按地区筛选（SIN / NRT / HKG 等），每地区 Top N
- 输出格式 `IP:443#新加坡 🇸🇬 62ms`，行首一定是数字 IP，可直接复制；国旗只放 `#` 后面，放 IP 前面会失效
- 结果自动归档到桌面 `Cloudflare优选IP/` 文件夹：汇总 + 每地区一个文件 + 全量 CSV

**本次新增的修复（2026-11-10 厦门电信实测）：**
- 默认测速地址 `cf.xiu2.xyz/url` 已失效，返回 403，不再用
- `speed.cloudflare.com/__down?bytes=300000000` 的 HTTPS 大文件在当前网络下也返回 403
- 改用小文件 curl 补测下载：先试 HTTPS 2MB，403 / 0 速度时再试 HTTP 50MB（80 端口，绕 SNI 阻断）
- 延迟 200ms 以上直接过滤，下载为 0 的照实标注，不藏着

**2026-11-11 对比其他项目后的改进（CloudFlareScan / ip-optimizer）：**
- 地区码改用 `/cdn-cgi/trace` 拿（几百字节），不用下 2MB 再从响应头里抠 `colo:`，轻、快、不吃 403
- 先用 `/__down?bytes=0` 预检（流量为 0），通了再下真的文件，失败原因分得清
- 候选从 30 个提到 50 个，每段抽样从 100 个提到 200 个，基数大了更容易抓到更快的；默认测 HKG,TPE,NRT,LAX,SIN,ICN（香港、台湾、日本、美国、新加坡、韩国）
- 只保留 `172.64.*`：用户实测只有这段能在小火箭里通，162.159/104.18 全超时，其他段就算延迟低也不要

**2026-12-03 GitHub 核实 + TLS 握手阶段（用户实测：TCP 延迟低，但小火箭 VLESS 延迟高）：**
- GitHub API 2026-12-03 实测：XIU2 仍是最可靠引擎（★30,433，最新 release v2.3.5 2026-04-29，即当前版本，无需升级）；badafans/better-cloudflare-ip ★3,470 有 TLS 模式但 2026-05-25 后未更新；cf-speed-dns ★1,613 当天仍在更新但只是 cfst 封装、只测 TCP；cf-ip-picker（TLS/ECH 握手 + 自定义 SNI，方法最对）★0、2026-09-13 新项目，未采用；CFIP（xinerqu，★23，Windows 专属）点出 1034 问题：部分 IP 不服务你的域名；svip-s/cloudflare_ip 是别人在陕西移动测好的现成表，不适用厦门电信，已排除
- 新增 TLS 握手阶段：curl 直连候选 IP、SNI 用你自己的域名 tomxbb.eu.cc，测 TLS 握手耗时（time_appconnect），同时校验该 IP 是否真的服务这个域名（HTTP 200 才算，403/1034 排最后并标注“不服务域名”）；最终按 TLS 握手耗时排名，不再只按 TCP 延迟排名
- ip.txt 已按 Cloudflare 官方列表（2026-12-03 拉取）刷新：104.16.0.0/12 拆成 104.16.0.0/13 + 104.24.0.0/14（104.28-31 已不是 CF 段），172.64.0.0/13 补上 172.68-172.71 与 172.64.228.0/24；仍只保留 172.64.*
- 输出格式改为 `IP:443#新加坡 🇸🇬 TCP 62ms TLS 145ms`；全部结果.csv 新增 TLS 握手与服务域名两列

**2026-12-03 候选太少修复（连续两轮 全部结果.csv 只有 1 行）：**
- 根因：cfst 默认每个 /24 只随机测 1 个 IP，172.64.0.0/13 共 2048 个 /24，每轮只抽 2048 个；其中只有 1 个过了 TCP ≤200ms + 丢包 ≤0.2 的门槛。丢包那档最严：每 IP 只 ping 4 次，丢 1 个包丢包率就是 0.25 > 0.2，直接被筛掉
- 修复：`-tlr 0.2` 放宽到 `0.5`（4 次丢 2 个以内都进候选），真正的好坏由 TLS 阶段判断；候选上限 50→100；打印候选数和未拿到地区码的数量，薄轮一眼能看出来。注意：`-n` 是测速线程数（默认 200，最多 1000），不是抽样数量
- 首轮实测（厦门电信）：只有新加坡出 IP，TCP 约 69ms 但 TLS 476–683ms，证实慢在 TLS 层；最好的是 172.64.158.211（TLS 476ms）。端口对比同日实测：443 TLS 545ms 最快，8443 653ms、2053 707ms，换端口没用

**2026-12-03 每 /24 取 3 个随机 IP（放宽丢包后候选只从 1 个涨到 2 个）：**
- 根因不是丢包：-tlr 放宽到 0.5 后“可用”只从 2442 涨到 2474，说明大多数 172.64.* 是延迟 >200ms 被筛掉。cfst 默认每个 /24 只随机测 1 个 IP，172.64.0.0/13 共 2048 个 /24，每轮只抽 2048 个，命中率太低
- 修复：每 /24 取 3 个随机 IP（共约 6144 个），写进 sample-172.txt，用 `-f` 指定给 cfst；沙箱实测同一 /24 里的 3 个 IP 都会测，不会被合并采样；6144 个全测完约 20 秒，3760 个通过筛选。注意：`-n` 是测速线程数，不是抽样数量

## 快速开始（macOS Apple Silicon）

```bash
git clone https://github.com/Seeyou-eng/cloudflare-ip-selector-plus.git
cd cloudflare-ip-selector-plus
chmod +x install.sh cfst-region.sh   # GitHub 克隆后须先加执行权限
./install.sh        # 自动下载 cfst v2.3.5（Darwin arm64）
# 国内网络加速: MIRROR='https://ghfast.top/' ./install.sh
./cfst-region.sh    # 开始测速，约 5 分钟（候选 50 个，每段抽样 200 个）
```

## 用法

```bash
./cfst-region.sh                      # 默认 HKG,TPE,NRT,LAX,SIN,ICN（香港、台湾、日本、美国、新加坡、韩国），每地区 Top 4
./cfst-region.sh "SIN,NRT"            # 只测指定地区
./cfst-region.sh "SIN,NRT" 6          # 指定地区 + 每地区取 6 个
```

运行后自动更新桌面 `Cloudflare优选IP/` 文件夹：

| 文件 | 内容 |
| --- | --- |
| `最优IP-汇总.txt` | 全部地区优选列表（带日期） |
| `SIN-新加坡.txt` 等 | 每个地区独立文件 |
| `全部结果.csv` | 本次全量测速明细 |

输出示例（2026-12-03 起，带 TLS 握手耗时）：

```
Cloudflare 优选 IP（2026-12-03）
============================================================
# SIN（新加坡）:
172.64.53.126:443#新加坡 🇸🇬 TCP 62ms TLS 145ms
172.64.229.116:443#新加坡 🇸🇬 TCP 55ms TLS 150ms
```

## 测速前注意

- 测速前请先退出代理软件（Hiddify 等），否则延迟会失真，下载测速也可能失败
- 结果按 TLS 握手耗时排，标“不服务域名”的别填进小火箭；TLS 耗时才是小火箭真正要付的成本，TCP 延迟只作初筛
- 每次结果都不一样属正常：CFST 在每个 IP 段随机抽样，Cloudflare 路由也在动态变化
- HKG 等亚洲小众地区占比极低，随机抽样测不到属正常，建议优先用 SIN

## 测试记录

- 2026-11-10（厦门电信，Mac）：`cf.xiu2.xyz/url` 和 `https://speed.cloudflare.com/__down?bytes=300000000` 均报 HTTP 403，cfst 自带下载全为 0；`curl --resolve` 测 `https://speed.cloudflare.com/__down?bytes=2000000` 返回 200，`http://speed.cloudflare.com/__down?bytes=50000000` 返回 200。本项目据此改为 curl 小文件补测 + HTTP 兜底。
- 2026-11-10（本机 Linux，脚本逻辑跑通）：TCP 延迟测速 5955 个 IP 全部可用，curl 补测拿到地区码 + 下载速度 1.87-13.69 Mbps，输出 `最优IP-汇总.txt` / `全部结果.csv` 格式正确。因本机在美国，地区码为 ATL / DFW / LAX 等，SIN 未测到属正常；在厦门电信的 Mac 上应为 SIN / NRT，待用户在自己电脑上验证后为准。
- 2026-11-11（本机 Linux，新探针验证）：`/cdn-cgi/trace` 拿地区码通过（162.159.38.239 → DEN、104.18.35.43 → ORD、108.162.198.113 → MIA），`/__down?bytes=0` 预检全部通过，几百字节 + 0 流量，比原来下 2MB 拿地区码轻得多。

## 致谢

- [XIU2/CloudflareSpeedTest](https://github.com/XIU2/CloudflareSpeedTest) — 核心测速引擎（GPL-3.0）
- [chitongx/cloudflare-ip-selector](https://github.com/chitongx/cloudflare-ip-selector) — 地区筛选与桌面归档思路（MIT）

## License

本仓库的脚本（`install.sh` / `cfst-region.sh` / README）为 MIT License。`cfst` 二进制本身为 XIU2/CloudflareSpeedTest 的 GPL-3.0 作品，由 `install.sh` 在安装时从官方 Releases 下载，不随仓库分发。
