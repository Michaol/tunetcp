# TuneTCP

[![License: MITNC-1.0](https://img.shields.io/badge/license-MITNC--1.0-254cc4)](./LICENSE) ![Badge](https://hitscounter.dev/api/hit?url=https%3A%2F%2Fgithub.com%2FMichaol%2Ftunetcp&label=&icon=github&color=%23198754&message=&style=flat&tz=Asia%2FShanghai)

一个面向 Linux 服务器的 **POSIX `#!/bin/sh`** IPv4 / IPv6 / TCP / UDP 网络性能调优工具。零外部依赖，兼容 Debian / Ubuntu / CentOS / RHEL / Fedora / Alpine (BusyBox) 与 OpenWRT。

## v3.0.0 核心改进

- **严格 POSIX `#!/bin/sh`**：移除全部 Bashism 与 `grep -oP`，通过 `shellcheck -s sh` 零告警检查，原生兼容 BusyBox `sh` / `ping` / `awk`。
- **场景分档**：`--profile balanced`（默认，通用稳健）与 `--profile proxy`（代理 / VPN / QUIC 高并发优化）。
- **真正双栈与协议栈门控**：自动识别 `dual-stack` / `ipv4-only` / `ipv6-only`，写入前逐键检查 `/proc/sys` 是否存在；仅在 Linux `< 6.3` 且当前值 `< 65536` 时修复 `net.ipv6.route.max_size`（CVE-2023-52340）；启用双栈重定向加固（`net.ipv4.conf.*.accept_redirects=0`、`send_redirects=0`、`net.ipv6.conf.*.accept_redirects=0`），绝不触碰 `accept_ra` 与 `rp_filter`。
- **反 WARP / 物理网卡 RTT 探测**：自动排除 `warp` / `wg*` / `tun*` / `docker*` / `he-ipv6` 等虚拟接口，支持 `-t/--target` 指定原生参照 IP；识别并跳过 WARP/代理来源 IP；Anycast DNS 回退显式提示；修复子 Shell 丢值 Bug，使抖动补偿与丢包动态 `tcp_retries2` 真正生效。
- **校准的内存分级与安全 UDP 水位**：
  - `low` (`< 0.75 GiB`，覆盖 512MB / 411MiB 云机) / `medium` (`0.75–3.5 GiB`，覆盖 1GB KVM `0.93–0.94 GiB` 与 2GB 机器) / `high` (`>= 3.5 GiB`)。
  - 使用 `getconf PAGESIZE` 计算 `udp_mem`，并强制保证 `udp_mem_high >= 4 × rmem_max`，避免小内存或大页内核下 UDP/QUIC 倒挂丢包。
- **多队列 `mq` 保护**：多 TX 队列网卡保留/恢复 `mq` 根调度器并配合 `fq` 子队列，避免 `tc qdisc replace root fq` 退化为单锁队列。
- **严格只读 `--dry-run` 与 `--status`**：零写入、零 `modprobe`、零文件移动。
- **安全冲突处理、平滑升级与无重启可逆 `--uninstall`**：不再整文件移走 `/etc/sysctl.d/*.conf`，仅按行注释精确冲突键并备份至 `/var/lib/tunetcp/backups/`；未启用 `--with-conntrack` / `--with-vm` 时不会触碰 `/etc/sysctl.conf` 中的对应可选键；从 v2.5 升级时自动将运行时残留的 `tcp_abort_on_overflow` 与 `tcp_fastopen_connect` 复位为 `0`；安装前保存快照 `/var/lib/tunetcp/state.env`，`--uninstall` 还原原文件、运行时 sysctl 值与原 qdisc。
- **BBR 版本如实识别**：Linux 4.9+ 支持 BBRv1；BBRv2/BBRv3 **未合入主线标准内核**，仅在 XanMod 或定制内核暴露 `bbr2` / `tcp_bbr` v3 时自动启用与标注。

## 快速开始

```sh
wget -qO tunetcp.sh https://raw.githubusercontent.com/Michaol/tunetcp/main/tunetcp.sh && chmod +x tunetcp.sh

# 只读诊断当前 IPv4/IPv6/TCP/UDP 状态
./tunetcp.sh --status

# 只读预览配置（零副作用）
./tunetcp.sh --dry-run -m 1.92 -b 1000 -r 171 -p proxy -y

# 交互模式应用
./tunetcp.sh

# 非交互模式：指定原生参照 IP（避免 SSH 经代理/WARP 误测延迟）
./tunetcp.sh -t 203.0.113.10 -p proxy -y

# 卸载并恢复安装前快照
./tunetcp.sh --uninstall
```

## 命令行参数

```text
选项:
  -m, --mem <GiB>          指定内存大小（默认自动检测）
  -b, --bw <Mbps>          指定出口带宽（默认 1000）
  -r, --rtt <ms>           指定网络延迟（默认自动检测）
  --max-mb <4|8|16|32|64>  显式覆盖最大缓冲区档位（MiB）
  -t, --target <IP>        显式指定原生 IPv4/IPv6 RTT 测试目标
  -p, --profile <name>     调优档位: balanced (默认) | proxy
  --with-conntrack         调优 nf_conntrack 与 hashsize（仅在模块已加载时，持久化）
  --with-rps               配置 RPS/RFS 与 1:1 XPS（含 systemd/OpenRC 持久化）
  --with-vm                调优 fs.file-max 与 vm.swappiness/dirty_*
  -y, --yes                跳过交互确认
  --dry-run                严格只读预览（不写文件、不 modprobe、不改内核/网卡）
  --status                 仅查看当前网络栈状态（只读）
  --uninstall              恢复安装前快照、移除配置并还原运行时参数与原 qdisc
  -d, --debug              输出调试信息
  -v, --version            显示版本号
  -h, --help               显示帮助信息
```

## 参数档位对比

| 参数 | `balanced`（默认） | `proxy` | 说明 |
|------|-------------------|---------|------|
| `tcp_ecn` / `tcp_ecn_fallback` | `2` / `1` | `2` / `1` | 被动响应 ECN，避免中间盒黑洞与 BBRv1 冲突 |
| `tcp_fastopen` | `3` | `3` | 仅开启标准客户端+服务端 TFO（移除 bit 4 无 cookie） |
| `tcp_syn_retries` / `tcp_synack_retries` | `4` / `4` | `3` / `3` | 避免高丢包弱网建连过早超时 |
| `tcp_retries2` | `10`（丢包>1%→`12`, >5%→`15`） | `8`（>1%→`10`, >5%→`12`, >15%→`15`） | 基于真实丢包率动态调整 |
| `tcp_notsent_lowat` | 不修改 | `131072`（BDP≤16MB）/ `262144` | 降低发送队列延迟与队头阻塞 |
| `tcp_fin_timeout` | `30` | `20` | 兼顾回收效率与弱网兼容 |
| `tcp_tw_reuse` | `2`（仅 loopback） | `1`（依赖 timestamps） | 代理高并发出站复用 |
| `tcp_keepalive_*` | `600 / 30 / 3` | `300 / 15 / 3` | 及时清理失效连接 |
| `ip_local_port_range` | `10000 65535` | `10000 65535` | 避开常见服务高位端口 |
| `tcp_abort_on_overflow` / `tcp_thin_dupack` / `tcp_fastopen_connect` | **已移除** | **已移除** | 高危或 Linux 4.19+ 已废弃参数 |

## 内存分级

| 参数 | `low` (`< 0.75 GiB`) | `medium` (`0.75–3.5 GiB`) | `high` (`>= 3.5 GiB`) |
|------|----------------------|---------------------------|-----------------------|
| RAM 比例 / 硬上限 | `2%` / `8 MB` | `3%` / `32 MB` | `3%` / `64 MB` |
| `rmem_default` / `wmem_default` | `131072` | `262144` | `262144` |
| `optmem_max` | `65536` | `262144` | `524288` |
| `udp_rmem_min` / `udp_wmem_min` | `8192` | `16384` | `16384` |
| `udp_mem` 上限 | `max(3% RAM, 4×MAX)` | `max(6% RAM, 4×MAX)` | `max(8% RAM, 4×MAX)` |
| `somaxconn` | `4096` | `16384` (`proxy`: `32768`) | `65535` |
| `tcp_max_tw_buckets` | `32768` | `131072` | `min(RAM_MB×10, 262144)` |
| `conntrack_max`（仅 `--with-conntrack`） | `<= 65536` | `131072 / 262144` | `<= 524288` |

## 本地验证

```sh
shellcheck -s sh tunetcp.sh tests/test_tunetcp.sh
sh tests/test_tunetcp.sh
```

## 许可证

本项目采用 [MITNC-1.0](./LICENSE) 许可证。
