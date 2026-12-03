#!/usr/bin/env bash
# ============================================================
#  cfst-region.sh — Cloudflare 优选 IP（XIU2 引擎 + 地区筛选）
#
#  合并优点：
#   - XIU2/CloudflareSpeedTest v2.3.5：核心测速引擎，延迟测速准确
#   - chitongx/cloudflare-ip-selector：按地区筛选、桌面归档、
#     干净可复制格式 IP:端口#地区码，延迟+下载双指标
#
#  针对 2026-11-10 实测问题的修复：
#   1. cf.xiu2.xyz/url 已失效（403），不用
#   2. cfst 自带下载用大文件（300MB）HTTPS 在厦门电信报 403，
#      改为 curl 小文件补测：先 HTTPS 2MB，403/0 再试 HTTP 50MB
#      （80 端口，绕 SNI 阻断）
#   3. cfst 的 -httping 模式在部分网络下可用 IP 为 0（本机 Linux
#      实测），改用 TCP 延迟测速（最稳）+ curl 补测
#  2026-11-11 对比其他项目后的改进（CloudFlareScan / ip-optimizer）：
#   4. 地区码改用 /cdn-cgi/trace 拿（几百字节），不用下 2MB 再从
#      响应头里抠 colo:，轻、快、不吃 403
#   5. 先用 /__down?bytes=0 预检（流量为 0），通了再下真的文件，
#      失败原因分得清：预检不通是连通性问题，下载 0 是测速地址问题
# 2026-12-03 GitHub 核实 + TLS 握手阶段（用户实测：TCP 延迟低，但小火箭 VLESS 延迟高）：
#   GitHub API 2026-12-03 实测：XIU2 仍是最可靠引擎（★30,433，最新 release v2.3.5
#   2026-04-29，即当前版本，无需升级）；badafans/better-cloudflare-ip ★3,470
#   有 TLS 模式但 2026-05-25 后未更新；cf-speed-dns ★1,613 当天仍在更新但只是
#   cfst 封装、只测 TCP；cf-ip-picker（TLS/ECH 握手 + 自定义 SNI，方法最对）
#   ★0、2026-09-13 新项目，未采用；CFIP（xinerqu，★23，Windows 专属）点出
#   1034 问题：部分 IP 不服务你的域名；svip-s/cloudflare_ip 是别人在陕西移动
#   测好的现成表，不适用厦门电信，已排除。
#   结论：引擎不动，在本脚本里补一个 TLS 阶段——curl 直连候选 IP、SNI 用用户
#   自己的域名 tomxbb.eu.cc，测 TLS 握手耗时（time_appconnect），同时校验该 IP
#   是否真的服务这个域名（HTTP 200 才算，403/1034 排最后并标注）。
#   最终按 TLS 握手耗时排名，不再只按 TCP 延迟排名。
#   ip.txt 已按 Cloudflare 官方列表（2026-12-03 拉取）刷新：104.16.0.0/12
#   拆成 104.16.0.0/13 + 104.24.0.0/14（104.28-31 已不是 CF 段），
#   172.64.0.0/13 补上 172.68-172.71 与 172.64.228.0/24；仍只保留 172.64.*。
#
#  用法：
#    ./cfst-region.sh                      # 默认 HKG,TPE,NRT,LAX,SIN,ICN（香港、台湾、日本、美国、新加坡、韩国），每地区 Top 4
#    ./cfst-region.sh "SIN,NRT"            # 只测指定地区
#    ./cfst-region.sh "SIN,NRT" 6          # 指定地区 + 每地区取 6 个
#
#  输出（Mac：~/Desktop/Cloudflare优选IP/；Linux：~/Cloudflare优选IP/）：
#    最优IP-汇总.txt / 全部结果.csv / SIN-新加坡.txt 等每地区一个文件
#  每行格式：IP:443#新加坡 🇸🇬 62ms
#    行首一定是数字 IP；国旗只能放 # 后面的备注里，放 IP 前面会失效
#    延迟 200ms 以上不要；下载速度仍记在 全部结果.csv 里，不放在 txt 行里
#
#  依赖：同目录下的 cfst（v2.3.5）+ ip.txt，curl、python3
#  测速前请先退出代理软件（Hiddify 等），否则延迟会失真
# ============================================================
set -euo pipefail
cd "$(dirname "$0")"

CFST_BIN="./cfst"
# 补测下载：先 HTTPS 2MB，失败再 HTTP 50MB
DL_URL_HTTPS="https://speed.cloudflare.com/__down?bytes=2000000"
DL_URL_HTTP="http://speed.cloudflare.com/__down?bytes=50000000"

COLOS="${1:-HKG,TPE,NRT,LAX,SIN,ICN}"
TOP_N="${2:-4}"
PORT=443
if [ "$(uname -s)" = "Darwin" ]; then
  OUT_DIR="${HOME}/Desktop/Cloudflare优选IP"
else
  OUT_DIR="${HOME}/Cloudflare优选IP"
fi
# 2026-12-03 第三轮实测后的修复（放宽丢包后候选只从 1 个涨到 2 个）：
#   根因不是丢包：-tlr 放宽到 0.5 后“可用”只从 2442 涨到 2474，说明大多数
#   172.64.* 是延迟 >200ms 被筛掉，不是丢包。cfst 默认每个 /24 只随机测 1 个 IP，
#   172.64.0.0/13 共 2048 个 /24，每轮只抽 2048 个，命中率太低。
#   修复：每 /24 取 3 个随机 IP（共约 6144 个），写进 sample-172.txt，用 -f 指定
#   给 cfst；沙箱实测：同一 /24 里的 3 个 IP 都会测（-f 文件和 -ip 参数都一样），
#   不会被合并采样。ip.txt 现只作官方列表参考，不再直接喂给 cfst。
# 先按延迟取多少个候选，再用 curl 拿地区码 + 下载速度
# 2026-11-11 用户实测：只有 172.64 开头的能在小火箭里通，162.159/104.18 全超时，
#   所以只保留 172.64.*，其他段就算延迟低也不要
CANDIDATES="${CANDIDATES:-100}"
# 每 /24 取几个随机 IP（172.64.0.0/13 共 2048 个 /24，3 个约 6144 个候选）
PER_24="${PER_24:-3}"
IP_PREFIX="${IP_PREFIX:-172.64.}"

mkdir -p "$OUT_DIR"

echo "==> [1/2] TCP 延迟测速中（每地区 Top ${TOP_N}，延迟上限 200ms）..."
# 每 /24 取 PER_24 个随机 IP，写进 sample-172.txt 再喂给 cfst（-f）：
# 172.64.0.0/13 = 第二段 64-71 × 第三段 0-255，共 2048 个 /24；
# 每轮随机种子不同，抽到的 IP 不一样，多跑几轮等于多抽样
python3 - "$PER_24" << 'PYEOF'
import random, sys
per_24 = int(sys.argv[1])
random.seed()
with open("sample-172.txt", "w") as f:
    for second in range(64, 72):
        for third in range(256):
            for host in random.sample(range(1, 255), per_24):
                f.write(f"172.{second}.{third}.{host}\n")
PYEOF
echo "    已生成 sample-172.txt（每 /24 取 ${PER_24} 个随机 IP）"
# TCP 模式最稳；-dd 跳过 cfst 自带下载（403 重灾区，改用 curl 补测）
# -tlr 0.5（2026-12-03 由 0.2 放宽）：4 次 ping 丢 1 个包丢包率就是 0.25，0.2 会把
#   所有丢过 1 个包的 IP 全筛掉，厦门电信到 172.64.* 本来就丢包多，候选只剩 1 个；
#   放宽后真正的好坏由 TLS 阶段判断，烂的 TLS 耗时会把它排最后
if ! "$CFST_BIN" -dd -tl 200 -tlr 0.5 -n 200 -f sample-172.txt -o result.csv; then
  echo "!! CFST 延迟测速失败" >&2
  exit 1
fi
if [ ! -f result.csv ]; then
  echo "!! 未生成 result.csv，延迟测速可用 IP 为 0，请检查网络或代理是否已退出" >&2
  exit 1
fi

echo "==> [2/2] 为延迟最低的 ${CANDIDATES} 个 IP 补测 TLS 握手 + 地区码 + 下载速度（TLS 握手用你自己的域名 tomxbb.eu.cc 作 SNI，trace 拿地区，bytes=0 预检，curl 补下载）..."
COLOS="$COLOS" TOP_N="$TOP_N" PORT="$PORT" OUT_DIR="$OUT_DIR" \
CANDIDATES="$CANDIDATES" IP_PREFIX="$IP_PREFIX" DL_URL_HTTPS="$DL_URL_HTTPS" DL_URL_HTTP="$DL_URL_HTTP" \
env -u PYTHONPATH python3 << 'PYEOF'
import csv, os, collections, datetime, subprocess, re

colo_csv = os.environ["COLOS"]
top_n = int(os.environ["TOP_N"])
port = os.environ["PORT"]
out_dir = os.environ["OUT_DIR"]
candidates_n = int(os.environ["CANDIDATES"])
ip_prefix = os.environ.get("IP_PREFIX", "172.64.")
dl_https = os.environ["DL_URL_HTTPS"]
dl_http = os.environ["DL_URL_HTTP"]

# 地区码 -> (国家名, 国旗)，国旗只放 # 后面，绝不放 IP 前面
COUNTRY = {
    "SIN": ("新加坡", "🇸🇬"), "NRT": ("日本", "🇯🇵"),
    "HKG": ("香港", "🇭🇰"), "TPE": ("台湾", "🇹🇼"), "KHH": ("台湾", "🇹🇼"),
    "ICN": ("韩国", "🇰🇷"), "LAX": ("美国", "🇺🇸"), "SJC": ("美国", "🇺🇸"),
    "SEA": ("美国", "🇺🇸"), "FRA": ("德国", "🇩🇪"),
    "ORD": ("美国", "🇺🇸"), "DFW": ("美国", "🇺🇸"), "ATL": ("美国", "🇺🇸"),
    "DEN": ("美国", "🇺🇸"), "EWR": ("美国", "🇺🇸"), "MIA": ("美国", "🇺🇸"),
    "IAD": ("美国", "🇺🇸"),
}
REGION_NAMES = {
    "HKG": "香港", "NRT": "日本", "KHH": "台湾", "TPE": "台湾", "SIN": "新加坡",
    "ICN": "韩国", "LAX": "美国", "SJC": "美国", "SEA": "美国", "FRA": "德国",
    "ORD": "美国", "DFW": "美国", "ATL": "美国", "DEN": "美国", "EWR": "美国",
    "MIA": "美国", "IAD": "美国",
}
requested = [c.strip().upper() for c in colo_csv.split(",") if c.strip()]

with open("result.csv", newline='', encoding='utf-8-sig') as f:
    rows = list(csv.DictReader(f))

# 按延迟从低到高取候选（已在 cfst 里过滤了 200ms / 丢包）
# 只保留 172.64.*（用户实测只有这段能在小火箭里通），先过滤再取 Top N
cands = []
for r in rows:
    try:
        lat = float(r.get("平均延迟") or 9999)
    except ValueError:
        continue
    if lat > 200:
        continue
    ip = (r.get("IP 地址") or "").strip()
    if ip_prefix and not ip.startswith(ip_prefix):
        continue
    cands.append((lat, ip))
cands = sorted(cands)[:candidates_n]
if not cands:
    print(f"!! 延迟 200ms 内无 {ip_prefix}* 可用 IP")
    raise SystemExit(1)
print(f"172.64.* 候选：{len(cands)} 个（TCP ≤200ms，丢包 ≤0.5，进 TLS 阶段）")

def tls_probe(ip):
    """TLS 握手测速：用用户自己的域名 tomxbb.eu.cc 作 SNI，直连候选 IP。
    一次请求拿三样东西：TLS 握手耗时（time_appconnect，小火箭真正要付的成本）、
    地区码（trace 回包里的 colo=）、该 IP 是否真的服务这个域名（HTTP 200 才算，
    403/1034 说明这 IP 不服务你的域名，TCP 再快也不能用）。
    返回 (colo, tls_ms, serves)：serves 为 True/False/None（None = 没测到，如连接失败）。"""
    try:
        r = subprocess.run(
            ["curl", "-s", "--max-time", "8",
             "--resolve", f"tomxbb.eu.cc:443:{ip}",
             "-w", "\n%{time_appconnect} %{http_code}",
             "https://tomxbb.eu.cc/cdn-cgi/trace"],
            capture_output=True, text=True, timeout=12)
        out = r.stdout or ""
        lines = out.strip().splitlines()
        if not lines:
            return None, None, None
        parts = lines[-1].split()
        if len(parts) < 2:
            return None, None, None
        try:
            tls_ms = float(parts[0]) * 1000
        except ValueError:
            tls_ms = None
        code = parts[1]
        m = re.search(r"(?m)^colo=([A-Z]{3})\s*$", out)
        colo = m.group(1) if m else None
        serves = (code == "200")
        return colo, tls_ms, serves
    except Exception:
        return None, None, None

def get_colo(ip):
    """用 /cdn-cgi/trace 拿地区码，几百字节，不用下载。
    先 HTTPS 443，失败再试 HTTP 80，解析回包里的 colo=XXX。
    现只作 TLS 探针拿不到地区码时的兜底。"""
    for scheme, resolve_port in (("https", 443), ("http", 80)):
        try:
            r = subprocess.run(
                ["curl", "-s", "--max-time", "5",
                 "--resolve", f"speed.cloudflare.com:{resolve_port}:{ip}",
                 f"{scheme}://speed.cloudflare.com/cdn-cgi/trace"],
                capture_output=True, text=True, timeout=8)
            m = re.search(r"(?m)^colo=([A-Z]{3})\s*$", r.stdout or "")
            if m:
                return m.group(1)
        except Exception:
            continue
    return "N/A"

def precheck(ip):
    """用 /__down?bytes=0 预检，流量为 0，只验 HTTP 层通不通。
    先 HTTPS，失败再试 HTTP，返回 True/False。"""
    for scheme, resolve_port in (("https", 443), ("http", 80)):
        try:
            r = subprocess.run(
                ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
                 "--max-time", "5",
                 "--resolve", f"speed.cloudflare.com:{resolve_port}:{ip}",
                 f"{scheme}://speed.cloudflare.com/__down?bytes=0"],
                capture_output=True, text=True, timeout=8)
            if (r.stdout or "").strip() == "200":
                return True
        except Exception:
            continue
    return False

def download_mbps(ip):
    """下载测速：先 HTTPS 2MB，403/0 再试 HTTP 50MB，返回 Mbps。"""
    for url, resolve_port in ((dl_https, 443), (dl_http, 80)):
        try:
            r = subprocess.run(
                ["curl", "-s", "-o", "/dev/null",
                 "-w", "%{http_code} %{speed_download}",
                 "--max-time", "12",
                 "--resolve", f"speed.cloudflare.com:{resolve_port}:{ip}", url],
                capture_output=True, text=True, timeout=17)
            parts = (r.stdout or "").strip().split()
            if len(parts) >= 2 and parts[0] == "200":
                return float(parts[1]) * 8 / 1_000_000
        except Exception:
            continue
    return 0.0

def probe(ip):
    """四步：TLS 握手（用户域名，拿地区码 + TLS 耗时 + 是否服务该域名）
    -> 拿不到地区码时用 speed.cloudflare.com 补拿
    -> bytes=0 预检 -> 下载测速。
    返回 (colo, tls_ms, serves, mbps, 方法)。"""
    colo, tls_ms, serves = tls_probe(ip)
    if colo is None:
        colo = get_colo(ip)
    if not precheck(ip):
        return colo, tls_ms, serves, 0.0, "precheck-fail"
    mbps = download_mbps(ip)
    return colo, tls_ms, serves, mbps, "ok"

from concurrent.futures import ThreadPoolExecutor
with ThreadPoolExecutor(max_workers=10) as ex:
    probed = list(ex.map(lambda c: probe(c[1]), cands))

# 按地区分组；排名按 TLS 握手耗时（TLS 才是小火箭真正付的成本），
# 服务该域名的优先，不服务该域名的（serves=False，如 1034）排最后
def rank_key(x):
    tls_ms, lat, ip, mbps, serves = x
    tier = 0 if serves is True else (1 if serves is None else 2)
    return (tier, tls_ms if tls_ms is not None else 1e9, lat)

def format_line(ip, lat, tls_ms, serves, country, flag):
    if tls_ms is not None:
        line = f"{ip}:{port}#{country} {flag} TCP {lat:.0f}ms TLS {tls_ms:.0f}ms"
    else:
        line = f"{ip}:{port}#{country} {flag} TCP {lat:.0f}ms TLS 失败"
    if serves is False:
        line += " 不服务域名"
    return line

groups = collections.defaultdict(list)
for (lat, ip), (colo, tls_ms, serves, mbps, _method) in zip(cands, probed):
    groups[colo].append((tls_ms, lat, ip, mbps, serves))
na_count = len(groups.get("N/A", []))
if na_count:
    print(f"其中 {na_count} 个未拿到地区码（TLS 探针和 speed.cloudflare.com 兜底都失败）")

date_str = datetime.date.today().strftime("%Y-%m-%d")
lines = [f"Cloudflare 优选 IP（{date_str}）", "=" * 60]

for colo in requested:
    name = REGION_NAMES.get(colo, colo)
    country, flag = COUNTRY.get(colo, (name, ""))
    if colo not in groups:
        lines.append(f"# {colo}（{name}）: 本轮未测到可用 IP")
        continue
    top = sorted(groups[colo], key=rank_key)[:top_n]
    lines.append(f"# {colo}（{name}）:")
    with open(os.path.join(out_dir, f"{colo}-{name}.txt"), "w", encoding="utf-8") as f:
        f.write(f"# {colo}（{name}）Cloudflare 优选 IP Top{len(top)}（{date_str}，按 TLS 握手耗时排）\n")
        for tls_ms, lat, ip, mbps, serves in top:
            line = format_line(ip, lat, tls_ms, serves, country, flag)
            lines.append(line)
            f.write(line + "\n")

# 其余地区（不在请求列表里的）也汇总到文件末尾，方便参考
extra = [c for c in groups if c not in requested and c != "N/A"]
if extra:
    lines.append("# 其他地区（本轮测到，供参考）:")
    for colo in sorted(extra):
        country, flag = COUNTRY.get(colo, (colo, ""))
        for tls_ms, lat, ip, mbps, serves in sorted(groups[colo], key=rank_key)[:2]:
            lines.append(format_line(ip, lat, tls_ms, serves, country, flag))

with open(os.path.join(out_dir, "最优IP-汇总.txt"), "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")

with open(os.path.join(out_dir, "全部结果.csv"), "w", encoding="utf-8-sig", newline="") as f:
    w = csv.writer(f)
    w.writerow(["IP地址", "TCP延迟(ms)", "TLS握手(ms)", "下载速度(Mbps)", "地区码", "服务域名"])
    for (lat, ip), (colo, tls_ms, serves, mbps, _m) in zip(cands, probed):
        w.writerow([ip, f"{lat:.2f}", f"{tls_ms:.2f}" if tls_ms is not None else "",
                    f"{mbps:.2f}", colo,
                    "是" if serves is True else ("否" if serves is False else "未知")])

print("\n".join(lines))
print(f"\n✅ 已更新: {out_dir}")
print("   说明：排名按 TLS 握手耗时（SNI 用你自己的域名 tomxbb.eu.cc），不是 TCP 延迟；")
print("   地区码来自 /cdn-cgi/trace，下载速度与 TLS 耗时记在 全部结果.csv 里；")
print("   标“不服务域名”的 IP 不服务 tomxbb.eu.cc，别填进小火箭；预检不通的下载记为 0，")
print("   若下载全为 0，说明测速地址仍被拦，请换时间或换网络再测")
PYEOF
echo "==> 完成"
