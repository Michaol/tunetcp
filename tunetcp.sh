#!/bin/sh
set -eu

# =============================================================================
# TuneTCP v3.0.0 - POSIX Linux IPv4/IPv6 TCP/UDP Network Optimization Tool
# - Strictly POSIX sh compliant (Debian/Ubuntu/RHEL/Fedora/Alpine BusyBox)
# - Dual-stack aware (IPv4 + IPv6, IPv4-only, IPv6-only)
# - Profiles: balanced (default) | proxy
# - Anti-WARP physical interface & native RTT detection
# - Read-only --dry-run / --status, line-only conflict handling, true --uninstall
# - Multi-queue mq qdisc protection and optional conntrack / RPS+XPS / VM modules
# https://github.com/Michaol/tunetcp
# =============================================================================

VERSION="3.0.0"
SYSCTL_TARGET="/etc/sysctl.d/999-net-bbr-fq.conf"
MODULES_LOAD_TARGET="/etc/modules-load.d/999-tunetcp.conf"
CONNTRACK_MODPROBE_TARGET="/etc/modprobe.d/999-tunetcp-conntrack.conf"
RPS_SYSTEMD_UNIT="/etc/systemd/system/tunetcp-rps.service"
RPS_OPENRC_SCRIPT="/etc/local.d/tunetcp-rps.start"
STATE_DIR="/var/lib/tunetcp"
STATE_FILE="/var/lib/tunetcp/state.env"
BACKUP_DIR="/var/lib/tunetcp/backups"
DISABLED_MARKER="# [TuneTCP-disabled] "

# --- Colors ---
GREEN=''
BLUE=''
YELLOW=''
RED=''
RESET=''

setup_colors() {
    if [ -t 2 ] && [ "${NO_COLOR:-0}" != "1" ]; then
        GREEN='\033[1;32m'
        BLUE='\033[1;34m'
        YELLOW='\033[1;33m'
        RED='\033[1;31m'
        RESET='\033[0m'
    fi
}
setup_colors

# --- Output helpers ---
note()  { printf '%b[i]%b %s\n' "$BLUE" "$RESET" "$*" >&2; }
ok()    { printf '%b[OK]%b %s\n' "$GREEN" "$RESET" "$*" >&2; }
warn()  { printf '%b[!]%b %s\n' "$YELLOW" "$RESET" "$*" >&2; }
bad()   { printf '%b[!!]%b %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
debug() {
    if [ "${DEBUG:-0}" = "1" ]; then
        printf '%b[DEBUG]%b %s\n' "$BLUE" "$RESET" "$*" >&2
    fi
}

# --- Defaults & globals ---
MEM_G=""
BW_Mbps="1000"
RTT_ms=""
MAX_MB_OVERRIDE=""
TARGET_IP=""
PROFILE="balanced"
WITH_CONNTRACK=0
WITH_RPS=0
WITH_VM=0
SKIP_CONFIRM=0
DO_UNINSTALL=0
DO_STATUS=0
DRY_RUN=0

MEM_BYTES=""
MEM_TIER=""
BDP_BYTES=""
PAGESIZE="4096"
INTERFACE=""
PRIMARY_IPV6=""
CPU_CORES="1"
TX_QUEUES="1"
RX_QUEUES="1"
HAS_IPV4=0
HAS_IPV6=0
STACK_MODE="unknown"
KERNEL_VER=""
KERNEL_MAJOR="0"
KERNEL_MINOR="0"
HAS_BBR=0
BBR_ALGO=""
BBR_LABEL="none"
CONNTRACK_AVAILABLE=0
RPS_CONFIGURED=0
RTT_JITTER=""
RTT_LOSS=""
RTT_TARGET=""
RTT_IS_ANYCAST=0
RTT_ERROR=""

# Calculated values
RAM_PCT="0.03"
CAP_MB="32"
MAX_MB="16"
MAX_MB_DISPLAY="16"
MAX_BYTES="16777216"
DEF_BUF="262144"
OPTMEM_MAX="262144"
UDP_BUF_MIN="16384"
UDP_MEM=""
SOMAXCONN="16384"
NETDEV_BACKLOG="65535"
MAX_TW_BUCKETS="131072"
TCP_SYN_RETRIES="4"
TCP_SYNACK_RETRIES="4"
TCP_RETRIES2="10"
TCP_FIN_TIMEOUT="30"
TCP_TW_REUSE="2"
TCP_KA_TIME="600"
TCP_KA_INTVL="30"
TCP_KA_PROBES="3"
TCP_NOTSENT_LOWAT=""
CONNTRACK_MAX=""
CONNTRACK_HASHSIZE=""
FS_FILE_MAX=""
VM_SWAPPINESS=""

# Tracked runtime state
BACKUP_TS=""
SAVED_BACKUP_LIST=""
SAVED_QDISC=""
TMP_FILES=""

# List of all sysctl keys managed or potentially written by TuneTCP v3
MANAGED_KEYS="net.core.default_qdisc \
net.core.rmem_default \
net.core.wmem_default \
net.core.rmem_max \
net.core.wmem_max \
net.core.optmem_max \
net.core.somaxconn \
net.core.netdev_max_backlog \
net.core.netdev_budget \
net.core.netdev_budget_usecs \
net.ipv4.tcp_congestion_control \
net.ipv4.tcp_rmem \
net.ipv4.tcp_wmem \
net.ipv4.tcp_moderate_rcvbuf \
net.ipv4.tcp_slow_start_after_idle \
net.ipv4.tcp_mtu_probing \
net.ipv4.tcp_window_scaling \
net.ipv4.tcp_timestamps \
net.ipv4.tcp_sack \
net.ipv4.tcp_syncookies \
net.ipv4.tcp_ecn \
net.ipv4.tcp_ecn_fallback \
net.ipv4.tcp_fastopen \
net.ipv4.tcp_retries1 \
net.ipv4.tcp_retries2 \
net.ipv4.tcp_syn_retries \
net.ipv4.tcp_synack_retries \
net.ipv4.tcp_fin_timeout \
net.ipv4.tcp_tw_reuse \
net.ipv4.tcp_keepalive_time \
net.ipv4.tcp_keepalive_intvl \
net.ipv4.tcp_keepalive_probes \
net.ipv4.tcp_max_syn_backlog \
net.ipv4.tcp_max_tw_buckets \
net.ipv4.tcp_notsent_lowat \
net.ipv4.ip_local_port_range \
net.ipv4.udp_rmem_min \
net.ipv4.udp_wmem_min \
net.ipv4.udp_mem \
net.ipv4.conf.all.accept_redirects \
net.ipv4.conf.default.accept_redirects \
net.ipv4.conf.all.send_redirects \
net.ipv6.conf.all.accept_redirects \
net.ipv6.conf.default.accept_redirects \
net.ipv6.route.max_size \
net.netfilter.nf_conntrack_max \
net.netfilter.nf_conntrack_tcp_timeout_established \
net.netfilter.nf_conntrack_tcp_timeout_time_wait \
fs.file-max \
vm.swappiness \
vm.dirty_ratio \
vm.dirty_background_ratio"

# Legacy harmful/deprecated keys commented out when cleaning old configs
LEGACY_KEYS="net.ipv4.tcp_abort_on_overflow \
net.ipv4.tcp_thin_dupack \
net.ipv4.tcp_thin_linear_timeouts \
net.ipv4.tcp_fastopen_connect"

# --- Cleanup trap ---
cleanup_tmp() {
    for _ct_f in $TMP_FILES; do
        if [ -n "$_ct_f" ] && [ -f "$_ct_f" ]; then
            rm -f "$_ct_f" 2>/dev/null || true
        fi
    done
}
trap cleanup_tmp EXIT INT TERM

# --- Basic validators ---
is_num() {
    awk -v v="$1" 'BEGIN { exit (v ~ /^[0-9]+([.][0-9]+)?$/) ? 0 : 1 }'
}

is_int() {
    awk -v v="$1" 'BEGIN { exit (v ~ /^[0-9]+$/) ? 0 : 1 }'
}

is_ipv6() {
    case "$1" in
        *:*) return 0 ;;
        *)   return 1 ;;
    esac
}

is_ipv4() {
    awk -v ip="$1" '
        BEGIN {
            if (ip !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) exit 1
            n = split(ip, a, ".")
            if (n != 4) exit 1
            for (i = 1; i <= 4; i++) {
                if (a[i] < 0 || a[i] > 255) exit 1
            }
            exit 0
        }
    '
}

is_valid_ip() {
    is_ipv4 "$1" || awk -v ip="$1" 'BEGIN { exit (ip ~ /^[0-9A-Fa-f:]+$/ && ip ~ /:/) ? 0 : 1 }'
}

is_warp_or_proxy_ip() {
    _iw_ip="$1"
    case "$_iw_ip" in
        104.28.*|172.16.0.*|100.64.*|2a09:bac*|2A09:BAC*|2606:4700:*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

is_virtual_iface() {
    case "$1" in
        lo|warp|wg*|tun*|tap*|tailscale*|docker*|br-*|veth*|sit*|he-ipv6*|virbr*|cni*|flannel*|cali*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

require_opt_arg() {
    _roa_opt="$1"
    _roa_argc="$2"
    if [ "$_roa_argc" -lt 2 ]; then
        bad "Option ${_roa_opt} requires an argument (use -h for help)"
    fi
}

key_to_proc_path() {
    _kp_key="$1"
    printf '/proc/sys/%s\n' "$(printf '%s' "$_kp_key" | tr '.' '/')"
}

sysctl_key_exists() {
    if [ "${TUNETCP_SKIP_PROC_CHECK:-0}" = "1" ]; then
        return 0
    fi
    _ske_path=$(key_to_proc_path "$1")
    [ -e "$_ske_path" ]
}

read_sysctl_raw() {
    _rsr_path=$(key_to_proc_path "$1")
    if [ -r "$_rsr_path" ]; then
        tr '\t' ' ' < "$_rsr_path" | awk '{$1=$1; print}'
    fi
}

# --- Help & version ---
show_help() {
    cat <<EOF
TuneTCP v${VERSION} - POSIX Linux IPv4/IPv6 TCP/UDP Network Optimization Tool

Usage: $0 [options]

Options:
  -m, --mem <GiB>          Memory size in GiB (default: auto-detect)
  -b, --bw <Mbps>          Bandwidth in Mbps (default: 1000)
  -r, --rtt <ms>           RTT latency in ms (default: auto-detect)
  --max-mb <4|8|16|32|64>  Override buffer max bucket size in MiB
  -t, --target <IP>        Explicit native IPv4/IPv6 RTT test target
  -p, --profile <name>     Tuning profile: balanced (default) | proxy
  --with-conntrack         Tune nf_conntrack + hashsize (only if already loaded)
  --with-rps               Configure RPS/RFS + 1:1 XPS with persistence
  --with-vm                Tune fs.file-max and vm.swappiness/dirty_*
  -y, --yes                Skip interactive confirmation
  --dry-run                Strict read-only preview (no writes, no modprobe)
  --status                 Show current IPv4/IPv6/TCP/UDP stack status (read-only)
  --uninstall              Restore pre-change snapshot, sysctl values and qdisc
  -d, --debug              Enable debug output
  -v, --version            Show version
  -h, --help               Show this help

Examples:
  $0 --status
  $0 --dry-run -m 1.92 -b 1000 -r 171 -p proxy -y
  $0 -t 203.0.113.10 -p proxy -y
  $0 --uninstall
EOF
    exit 0
}

show_version() {
    printf 'TuneTCP v%s\n' "$VERSION"
    exit 0
}

# --- Environment & hardware detection ---
require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        bad "Please run as root (current UID: $(id -u))"
    fi
    debug "Root privilege confirmed"
}

check_requirements() {
    _cr_missing=""
    for _cr_tool in awk sed tr grep sysctl; do
        if ! command -v "$_cr_tool" >/dev/null 2>&1; then
            _cr_missing="${_cr_missing}${_cr_tool} "
        fi
    done
    if [ -n "$_cr_missing" ]; then
        bad "Missing required tools: ${_cr_missing}"
    fi
    if ! command -v ip >/dev/null 2>&1; then
        warn "ip command not found; interface and route detection may be limited"
    fi
}

detect_pagesize() {
    if [ -n "${TUNETCP_PAGESIZE:-}" ] && is_int "$TUNETCP_PAGESIZE"; then
        PAGESIZE="$TUNETCP_PAGESIZE"
        return 0
    fi
    if command -v getconf >/dev/null 2>&1; then
        _dp_ps=$(getconf PAGESIZE 2>/dev/null || echo "4096")
    else
        _dp_ps="4096"
    fi
    if is_int "$_dp_ps" && [ "$_dp_ps" -ge 4096 ]; then
        PAGESIZE="$_dp_ps"
    else
        PAGESIZE="4096"
    fi
    debug "PAGESIZE=$PAGESIZE"
}

detect_cpu_cores() {
    if command -v nproc >/dev/null 2>&1; then
        CPU_CORES=$(nproc 2>/dev/null || echo "1")
    elif [ -r /proc/cpuinfo ]; then
        CPU_CORES=$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo "1")
    else
        CPU_CORES="1"
    fi
    if ! is_int "$CPU_CORES" || [ "$CPU_CORES" -lt 1 ]; then
        CPU_CORES="1"
    fi
    debug "CPU_CORES=$CPU_CORES"
}

detect_default_iface() {
    INTERFACE=""
    if command -v ip >/dev/null 2>&1; then
        for _ddi_cand in $(ip -o -4 route show to default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}'); do
            if ! is_virtual_iface "$_ddi_cand"; then
                INTERFACE="$_ddi_cand"
                break
            fi
        done
        if [ -z "$INTERFACE" ]; then
            for _ddi_cand in $(ip -o -6 route show to default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}'); do
                if ! is_virtual_iface "$_ddi_cand"; then
                    INTERFACE="$_ddi_cand"
                    break
                fi
            done
        fi
        if [ -z "$INTERFACE" ]; then
            for _ddi_cand in $(ip -o link show 2>/dev/null | awk -F': ' '/UP/ {sub(/@.*/,"",$2); print $2}'); do
                if ! is_virtual_iface "$_ddi_cand"; then
                    INTERFACE="$_ddi_cand"
                    break
                fi
            done
        fi
    fi
    debug "INTERFACE=${INTERFACE:-none}"
}

detect_queues() {
    RX_QUEUES="0"
    TX_QUEUES="0"
    if [ -n "$INTERFACE" ] && [ -d "/sys/class/net/${INTERFACE}/queues" ]; then
        RX_QUEUES=$(find "/sys/class/net/${INTERFACE}/queues" -maxdepth 1 -name 'rx-*' 2>/dev/null | wc -l | awk '{print $1}')
        TX_QUEUES=$(find "/sys/class/net/${INTERFACE}/queues" -maxdepth 1 -name 'tx-*' 2>/dev/null | wc -l | awk '{print $1}')
    fi
    debug "Queues for ${INTERFACE:-none}: RX=$RX_QUEUES TX=$TX_QUEUES"
}

detect_ip_stack() {
    HAS_IPV4=0
    HAS_IPV6=0
    PRIMARY_IPV6=""

    if [ -d /proc/sys/net/ipv4 ]; then
        if command -v ip >/dev/null 2>&1; then
            if ip -4 route show to default 2>/dev/null | grep -q 'default'; then
                HAS_IPV4=1
            elif ip -o -4 addr show scope global 2>/dev/null | grep -q 'inet '; then
                HAS_IPV4=1
            fi
        else
            HAS_IPV4=1
        fi
    fi

    if [ -d /proc/sys/net/ipv6 ]; then
        _dis_v6=$(read_sysctl_raw "net.ipv6.conf.all.disable_ipv6")
        if [ "${_dis_v6:-0}" = "0" ]; then
            if command -v ip >/dev/null 2>&1; then
                if [ -n "$INTERFACE" ]; then
                    PRIMARY_IPV6=$(ip -o -6 addr show dev "$INTERFACE" scope global 2>/dev/null | awk '{print $4}' | cut -d'/' -f1 | head -n 1)
                fi
                if [ -n "$PRIMARY_IPV6" ]; then
                    HAS_IPV6=1
                elif ip -6 route show to default 2>/dev/null | grep -q 'default'; then
                    HAS_IPV6=1
                fi
            else
                HAS_IPV6=1
            fi
        fi
    fi

    if [ "$HAS_IPV4" = "1" ] && [ "$HAS_IPV6" = "1" ]; then
        STACK_MODE="dual-stack"
    elif [ "$HAS_IPV4" = "1" ]; then
        STACK_MODE="ipv4-only"
    elif [ "$HAS_IPV6" = "1" ]; then
        STACK_MODE="ipv6-only"
    else
        STACK_MODE="unknown"
    fi
    debug "STACK_MODE=$STACK_MODE PRIMARY_IPV6=${PRIMARY_IPV6:-none}"
}

detect_kernel_and_bbr() {
    _dk_allow_modprobe="${1:-0}"
    KERNEL_VER=$(uname -r 2>/dev/null | cut -d'-' -f1 | cut -d'+' -f1)
    KERNEL_MAJOR=$(printf '%s' "$KERNEL_VER" | cut -d'.' -f1)
    KERNEL_MINOR=$(printf '%s' "$KERNEL_VER" | cut -d'.' -f2)
    is_int "$KERNEL_MAJOR" || KERNEL_MAJOR="0"
    is_int "$KERNEL_MINOR" || KERNEL_MINOR="0"

    HAS_BBR=0
    BBR_ALGO=""
    BBR_LABEL="unsupported"

    if [ "$KERNEL_MAJOR" -lt 4 ] || { [ "$KERNEL_MAJOR" -eq 4 ] && [ "$KERNEL_MINOR" -lt 9 ]; }; then
        warn "Kernel ${KERNEL_VER} is older than 4.9; BBR will be skipped"
        return 0
    fi

    if [ "$_dk_allow_modprobe" = "1" ] && command -v modprobe >/dev/null 2>&1; then
        modprobe tcp_bbr2 2>/dev/null || true
        modprobe tcp_bbr 2>/dev/null || true
    fi

    _dk_avail=$(read_sysctl_raw "net.ipv4.tcp_available_congestion_control")
    if printf ' %s ' "$_dk_avail" | grep -q ' bbr2 '; then
        HAS_BBR=1
        BBR_ALGO="bbr2"
        BBR_LABEL="BBRv2 (bbr2)"
    elif printf ' %s ' "$_dk_avail" | grep -q ' bbr '; then
        HAS_BBR=1
        BBR_ALGO="bbr"
        BBR_LABEL="BBRv1 (bbr)"
        if command -v modinfo >/dev/null 2>&1; then
            _dk_bbr_ver=$(modinfo -F version tcp_bbr 2>/dev/null || echo "")
            case "$_dk_bbr_ver" in
                3|3.*) BBR_LABEL="BBRv3 (via bbr)" ;;
                2|2.*) BBR_LABEL="BBRv2 (via bbr)" ;;
            esac
        fi
    elif [ "$_dk_allow_modprobe" = "0" ]; then
        if [ -d "/lib/modules/$(uname -r 2>/dev/null)/kernel/net/ipv4" ] && \
           ls "/lib/modules/$(uname -r 2>/dev/null)/kernel/net/ipv4"/tcp_bbr* >/dev/null 2>&1; then
            HAS_BBR=1
            BBR_ALGO="bbr"
            BBR_LABEL="BBR (module present, will load on apply)"
        fi
    fi
    debug "KERNEL=${KERNEL_VER} HAS_BBR=${HAS_BBR} BBR_ALGO=${BBR_ALGO:-none} (${BBR_LABEL})"
}

detect_conntrack() {
    CONNTRACK_AVAILABLE=0
    if [ -e /proc/sys/net/netfilter/nf_conntrack_max ]; then
        CONNTRACK_AVAILABLE=1
    fi
    debug "CONNTRACK_AVAILABLE=$CONNTRACK_AVAILABLE"
}

get_mem_gib() {
    if [ ! -r /proc/meminfo ]; then
        warn "Cannot read /proc/meminfo, defaulting to 1 GiB"
        printf '1\n'
        return 0
    fi
    _gmg_kib=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null)
    if [ -z "$_gmg_kib" ] || ! is_int "$_gmg_kib" || [ "$_gmg_kib" -le 0 ]; then
        warn "Failed to detect memory, defaulting to 1 GiB"
        printf '1\n'
        return 0
    fi
    awk -v kib="$_gmg_kib" 'BEGIN { printf "%.2f\n", kib / 1024 / 1024 }'
}

# Memory tiers calibrated against real cloud VMs (1GB KVM MemTotal is ~0.93-0.94 GiB)
get_mem_tier() {
    _gmt_mem="$1"
    if awk -v m="$_gmt_mem" 'BEGIN { exit (m < 0.75) ? 0 : 1 }'; then
        MEM_TIER="low"
    elif awk -v m="$_gmt_mem" 'BEGIN { exit (m < 3.5) ? 0 : 1 }'; then
        MEM_TIER="medium"
    else
        MEM_TIER="high"
    fi
    debug "MEM_TIER=${MEM_TIER} (${_gmt_mem} GiB)"
}

# --- Pure POSIX ping parser (supports iputils & BusyBox output) ---
parse_ping_output() {
    _ppo_text="$1"
    RTT_ms=""
    RTT_JITTER=""
    RTT_LOSS=""
    RTT_ERROR=""

    if printf '%s\n' "$_ppo_text" | grep -qiE 'Port unreachable|Administratively prohibited|Destination unreachable'; then
        RTT_ERROR="unreachable"
    fi

    _ppo_parsed=$(printf '%s\n' "$_ppo_text" | awk '
        BEGIN { loss=""; avg=""; mdev=""; }
        /packet loss/ {
            if (match($0, /[0-9]+([.][0-9]+)?%/)) {
                loss = substr($0, RSTART, RLENGTH - 1)
            }
        }
        /^(rtt|round-trip) min\/avg\/max/ {
            eq = index($0, "=")
            if (eq > 0) {
                rest = substr($0, eq + 1)
                gsub(/^[[:space:]]+/, "", rest)
                sub(/[[:space:]].*$/, "", rest)
                n = split(rest, vals, "/")
                if (n >= 2 && vals[2] ~ /^[0-9]+([.][0-9]+)?$/) {
                    avg = vals[2]
                }
                if (n >= 4 && vals[4] ~ /^[0-9]+([.][0-9]+)?$/) {
                    mdev = vals[4]
                }
            }
        }
        END {
            printf "%s|%s|%s\n", avg, mdev, loss
        }
    ')

    _ppo_avg=$(printf '%s' "$_ppo_parsed" | cut -d'|' -f1)
    _ppo_mdev=$(printf '%s' "$_ppo_parsed" | cut -d'|' -f2)
    _ppo_loss=$(printf '%s' "$_ppo_parsed" | cut -d'|' -f3)

    if [ -n "$_ppo_loss" ]; then
        RTT_LOSS="$_ppo_loss"
    fi
    if [ -n "$_ppo_avg" ]; then
        RTT_ms=$(awk -v a="$_ppo_avg" 'BEGIN { r = int(a + 0.5); if (r < 1) r = 1; printf "%d\n", r }')
        RTT_JITTER="$_ppo_mdev"
        [ -z "$RTT_LOSS" ] && RTT_LOSS="0"
        return 0
    fi
    return 1
}

run_ping_cmd() {
    _rpc_target="$1"
    _rpc_count="$2"
    _rpc_wait="$3"
    _rpc_out=""
    _rpc_rc=0

    if is_ipv6 "$_rpc_target"; then
        if [ -n "$PRIMARY_IPV6" ] && ping -6 -I "$PRIMARY_IPV6" -c 1 -W "$_rpc_wait" "$_rpc_target" >/dev/null 2>&1; then
            _rpc_out=$(ping -6 -I "$PRIMARY_IPV6" -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
        elif ping -6 -c 1 -W "$_rpc_wait" "$_rpc_target" >/dev/null 2>&1; then
            if [ -n "$INTERFACE" ]; then
                _rpc_out=$(ping -6 -I "$INTERFACE" -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            else
                _rpc_out=$(ping -6 -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            fi
        elif command -v ping6 >/dev/null 2>&1; then
            if [ -n "$INTERFACE" ]; then
                _rpc_out=$(ping6 -I "$INTERFACE" -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            else
                _rpc_out=$(ping6 -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            fi
        else
            _rpc_out=$(ping -6 -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
        fi
    else
        if [ -n "$INTERFACE" ]; then
            _rpc_out=$(ping -4 -I "$INTERFACE" -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            if [ "$_rpc_rc" -ne 0 ] && printf '%s\n' "$_rpc_out" | grep -qiE 'invalid option|unrecognized option'; then
                _rpc_rc=0
                _rpc_out=$(ping -I "$INTERFACE" -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            fi
        else
            _rpc_out=$(ping -4 -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            if [ "$_rpc_rc" -ne 0 ] && printf '%s\n' "$_rpc_out" | grep -qiE 'invalid option|unrecognized option'; then
                _rpc_rc=0
                _rpc_out=$(ping -c "$_rpc_count" -W "$_rpc_wait" "$_rpc_target" 2>&1) || _rpc_rc=$?
            fi
        fi
    fi

    PING_LAST_OUTPUT="$_rpc_out"
    PING_LAST_RC="$_rpc_rc"
}

# Runs in current shell (never via command substitution) so globals persist
detect_rtt() {
    _dr_target=""
    _dr_desc=""
    RTT_IS_ANYCAST=0
    RTT_JITTER=""
    RTT_LOSS=""
    RTT_TARGET=""
    RTT_ERROR=""

    # 1. Explicit --target
    if [ -n "$TARGET_IP" ]; then
        if ! is_valid_ip "$TARGET_IP"; then
            bad "Invalid --target IP: ${TARGET_IP}"
        fi
        _dr_target="$TARGET_IP"
        _dr_desc="target ${_dr_target}"
    fi

    # 2. SSH client IP (skip if WARP/proxy IP)
    if [ -z "$_dr_target" ] && [ -n "${SSH_CONNECTION:-}" ]; then
        _dr_ssh_ip=$(printf '%s' "$SSH_CONNECTION" | awk '{print $1}')
        if is_valid_ip "$_dr_ssh_ip"; then
            if is_warp_or_proxy_ip "$_dr_ssh_ip"; then
                warn "SSH client IP (${_dr_ssh_ip}) looks like WARP/proxy; skipping it for RTT detection"
                warn "Pass -t <native-client-ip> or -r <ms> to measure real client latency"
            else
                _dr_target="$_dr_ssh_ip"
                _dr_desc="SSH client ${_dr_target}"
                note "Auto-detected native SSH client IP: ${_dr_target}"
            fi
        fi
    fi

    # 3. Interactive prompt with presets
    if [ -z "$_dr_target" ] && [ "$SKIP_CONFIRM" != "1" ] && [ -r /dev/tty ]; then
        note "No native client IP detected for RTT measurement."
        note "Presets: 20ms (same region), 60ms (Asia/regional), 180ms (intercontinental)"
        printf 'Enter client IP to ping, or RTT in ms [150]: ' >&2
        read -r _dr_inp </dev/tty || _dr_inp=""
        if [ -n "$_dr_inp" ]; then
            if is_num "$_dr_inp"; then
                RTT_ms="$_dr_inp"
                return 0
            elif is_valid_ip "$_dr_inp"; then
                _dr_target="$_dr_inp"
                _dr_desc="client ${_dr_target}"
            else
                warn "Unrecognized input '${_dr_inp}', trying fallback targets"
            fi
        fi
    fi

    if ! command -v ping >/dev/null 2>&1; then
        warn "ping command not available, defaulting RTT to 150 ms"
        RTT_ms="150"
        return 0
    fi

    # 4. Anycast DNS fallback (flagged explicitly)
    if [ -z "$_dr_target" ]; then
        _dr_fallbacks=""
        if [ "$HAS_IPV4" = "1" ]; then
            _dr_fallbacks="1.1.1.1 8.8.8.8 223.5.5.5"
        fi
        if [ "$HAS_IPV6" = "1" ]; then
            _dr_fallbacks="${_dr_fallbacks} 2606:4700:4700::1111 2001:4860:4860::8888 2400:3200::1"
        fi
        for _dr_fb in $_dr_fallbacks; do
            run_ping_cmd "$_dr_fb" 1 2
            if [ "$PING_LAST_RC" -eq 0 ]; then
                _dr_target="$_dr_fb"
                _dr_desc="Anycast DNS ${_dr_target}"
                RTT_IS_ANYCAST=1
                break
            fi
        done
    fi

    if [ -z "$_dr_target" ]; then
        warn "All RTT ping targets failed, defaulting to 150 ms"
        RTT_ms="150"
        return 0
    fi

    note "Testing RTT to ${_dr_desc} via ${INTERFACE:-default} (10 packets)..."
    run_ping_cmd "$_dr_target" 10 2
    if parse_ping_output "$PING_LAST_OUTPUT"; then
        RTT_TARGET="$_dr_target"
        ok "RTT: ${RTT_ms} ms, Jitter: ${RTT_JITTER:-N/A} ms, Loss: ${RTT_LOSS:-0}%"
        if [ "$RTT_IS_ANYCAST" = "1" ]; then
            warn "Measured against Anycast DNS (${_dr_target}); this may underestimate cross-border RTT"
        elif awk -v r="$RTT_ms" 'BEGIN { exit (r < 5) ? 0 : 1 }'; then
            warn "Very low RTT (${RTT_ms} ms) detected; verify target is not same-DC/Anycast/proxy"
        fi
    else
        if [ "$RTT_ERROR" = "unreachable" ]; then
            warn "Ping to ${_dr_target} blocked/unreachable (firewall may drop ICMP); defaulting to 150 ms"
        else
            warn "Ping to ${_dr_target} returned no usable stats; defaulting to 150 ms"
        fi
        RTT_ms="150"
        RTT_JITTER=""
        RTT_LOSS=""
        RTT_TARGET=""
    fi
}

# --- Parameter validation & calculation ---
validate_params() {
    if ! is_num "$MEM_G"; then
        bad "Invalid memory value (must be numeric GiB): ${MEM_G}"
    fi
    if ! awk -v m="$MEM_G" 'BEGIN { exit (m >= 0.1 && m <= 1024) ? 0 : 1 }'; then
        bad "Memory out of range (0.1-1024 GiB): ${MEM_G}"
    fi
    if ! is_int "$BW_Mbps" || [ "$BW_Mbps" -lt 1 ] || [ "$BW_Mbps" -gt 100000 ]; then
        bad "Bandwidth out of range (1-100000 Mbps): ${BW_Mbps}"
    fi
    if ! is_num "$RTT_ms"; then
        bad "Invalid RTT value (must be numeric ms): ${RTT_ms}"
    fi
    if ! awk -v r="$RTT_ms" 'BEGIN { exit (r >= 1 && r <= 10000) ? 0 : 1 }'; then
        bad "RTT out of range (1-10000 ms): ${RTT_ms}"
    fi
    case "$PROFILE" in
        balanced|proxy) ;;
        *) bad "Invalid profile '${PROFILE}' (expected balanced or proxy)" ;;
    esac
    if [ -n "$MAX_MB_OVERRIDE" ]; then
        case "$MAX_MB_OVERRIDE" in
            4|8|16|32|64) ;;
            *) bad "Invalid --max-mb '${MAX_MB_OVERRIDE}' (expected 4, 8, 16, 32, or 64)" ;;
        esac
    fi
}

bucket_le_mb() {
    _blm_mb="${1:-0}"
    if [ "$_blm_mb" -ge 64 ]; then printf '64\n'
    elif [ "$_blm_mb" -ge 32 ]; then printf '32\n'
    elif [ "$_blm_mb" -ge 16 ]; then printf '16\n'
    elif [ "$_blm_mb" -ge 8 ]; then printf '8\n'
    else printf '4\n'
    fi
}

# Ensures udp_mem upper threshold >= max(4 * max_bytes, existing_high_when_reasonable)
calc_udp_mem() {
    _cum_mem_bytes="$1"
    _cum_max_bytes="$2"
    _cum_pagesize="$3"
    _cum_tier="$4"
    _cum_existing_high="${5:-0}"

    _cum_total_pages=$(awk -v m="$_cum_mem_bytes" -v ps="$_cum_pagesize" 'BEGIN { printf "%.0f\n", m / ps }')
    case "$_cum_tier" in
        low)    _cum_hi_pct="0.03" ;;
        medium) _cum_hi_pct="0.06" ;;
        high)   _cum_hi_pct="0.08" ;;
        *)      _cum_hi_pct="0.06" ;;
    esac

    _cum_hi_pages=$(awk -v p="$_cum_total_pages" -v pct="$_cum_hi_pct" 'BEGIN { printf "%.0f\n", p * pct }')
    _cum_floor_pages=$(awk -v b="$_cum_max_bytes" -v ps="$_cum_pagesize" 'BEGIN { f = int((4 * b + ps - 1) / ps); printf "%d\n", f }')

    if awk -v h="$_cum_hi_pages" -v f="$_cum_floor_pages" 'BEGIN { exit (h < f) ? 0 : 1 }'; then
        _cum_hi_pages="$_cum_floor_pages"
    fi
    if is_int "$_cum_existing_high" && [ "$_cum_existing_high" -gt 0 ]; then
        if awk -v ex="$_cum_existing_high" -v h="$_cum_hi_pages" -v tot="$_cum_total_pages" \
            'BEGIN { exit (ex > h && ex <= tot * 0.25) ? 0 : 1 }'; then
            _cum_hi_pages="$_cum_existing_high"
        fi
    fi

    _cum_lo_pages=$(awk -v h="$_cum_hi_pages" 'BEGIN { printf "%.0f\n", h * 0.50 }')
    _cum_pr_pages=$(awk -v h="$_cum_hi_pages" 'BEGIN { printf "%.0f\n", h * 0.75 }')
    printf '%s %s %s\n' "$_cum_lo_pages" "$_cum_pr_pages" "$_cum_hi_pages"
}

calc_xps_mask() {
    _cxm_cpu="$1"
    awk -v cpu="$_cxm_cpu" '
        BEGIN {
            if (cpu < 0) cpu = 0
            chunks = int(cpu / 32)
            bit = cpu % 32
            val = 1
            for (i = 0; i < bit; i++) val = val * 2
            out = sprintf("%x", val)
            for (c = 0; c < chunks; c++) out = out ",00000000"
            print out
        }
    '
}

calculate_params() {
    get_mem_tier "$MEM_G"
    MEM_BYTES=$(awk -v g="$MEM_G" 'BEGIN { printf "%.0f\n", g * 1024 * 1024 * 1024 }')
    BDP_BYTES=$(awk -v bw="$BW_Mbps" -v rtt="$RTT_ms" 'BEGIN { printf "%.0f\n", bw * 125 * rtt }')
    _cp_two_bdp=$(awk -v b="$BDP_BYTES" 'BEGIN { printf "%.0f\n", b * 2 }')

    case "$MEM_TIER" in
        low)    RAM_PCT="0.02"; CAP_MB="8" ;;
        medium) RAM_PCT="0.03"; CAP_MB="32" ;;
        high)   RAM_PCT="0.03"; CAP_MB="64" ;;
    esac

    if [ -n "$MAX_MB_OVERRIDE" ]; then
        MAX_MB="$MAX_MB_OVERRIDE"
        MAX_BYTES=$(awk -v mb="$MAX_MB" 'BEGIN { printf "%.0f\n", mb * 1024 * 1024 }')
        _cp_cap_bytes="$MAX_BYTES"
    else
        _cp_ram_bytes=$(awk -v m="$MEM_BYTES" -v p="$RAM_PCT" 'BEGIN { printf "%.0f\n", m * p }')
        _cp_cap_bytes=$(awk -v c="$CAP_MB" 'BEGIN { printf "%.0f\n", c * 1024 * 1024 }')
        _cp_raw=$(awk -v a="$_cp_two_bdp" -v b="$_cp_ram_bytes" -v c="$_cp_cap_bytes" \
            'BEGIN { m = a; if (b < m) m = b; if (c < m) m = c; printf "%.0f\n", m }')
        _cp_raw_mb=$(awk -v r="$_cp_raw" 'BEGIN { printf "%d\n", int(r / 1024 / 1024) }')
        MAX_MB=$(bucket_le_mb "$_cp_raw_mb")
        MAX_BYTES=$(awk -v mb="$MAX_MB" 'BEGIN { printf "%.0f\n", mb * 1024 * 1024 }')
    fi

    # High jitter compensation (+20%, strictly capped at tier cap)
    if [ -n "$RTT_JITTER" ] && is_num "$RTT_JITTER"; then
        if awk -v j="$RTT_JITTER" -v r="$RTT_ms" 'BEGIN { exit (r > 0 && j / r > 0.2) ? 0 : 1 }'; then
            _cp_adj=$(awk -v m="$MAX_BYTES" -v cap="$_cp_cap_bytes" \
                'BEGIN { n = m * 1.2; if (n > cap) n = cap; printf "%.0f\n", n }')
            if [ "$_cp_adj" != "$MAX_BYTES" ]; then
                MAX_BYTES="$_cp_adj"
                note "High jitter (${RTT_JITTER} ms / ${RTT_ms} ms RTT); buffer raised by 20% (capped)"
            fi
        fi
    fi
    MAX_MB_DISPLAY=$(awk -v b="$MAX_BYTES" 'BEGIN { v = b / 1048576; if (v == int(v)) printf "%d", v; else printf "%.1f", v }')

    case "$MEM_TIER" in
        low)
            DEF_BUF="131072"
            OPTMEM_MAX="65536"
            UDP_BUF_MIN="8192"
            MAX_TW_BUCKETS="32768"
            FS_FILE_MAX="262144"
            VM_SWAPPINESS="30"
            ;;
        medium)
            DEF_BUF="262144"
            OPTMEM_MAX="262144"
            UDP_BUF_MIN="16384"
            MAX_TW_BUCKETS="131072"
            FS_FILE_MAX="1048576"
            VM_SWAPPINESS="10"
            ;;
        high)
            DEF_BUF="262144"
            OPTMEM_MAX="524288"
            UDP_BUF_MIN="16384"
            MAX_TW_BUCKETS=$(awk -v m="$MEM_G" 'BEGIN { c = int(m * 1024 * 10); if (c > 262144) c = 262144; if (c < 131072) c = 131072; print c }')
            FS_FILE_MAX="2097152"
            VM_SWAPPINESS="10"
            ;;
    esac

    # Dynamic queue sizing
    if [ "$PROFILE" = "proxy" ]; then
        case "$MEM_TIER" in
            low)    SOMAXCONN="4096" ;;
            medium) SOMAXCONN="32768" ;;
            high)   SOMAXCONN="65535" ;;
        esac
    else
        case "$MEM_TIER" in
            low)    SOMAXCONN="4096" ;;
            medium) SOMAXCONN="16384" ;;
            high)   SOMAXCONN="65535" ;;
        esac
    fi

    if [ "$BW_Mbps" -ge 10000 ]; then
        _cp_bl="250000"
    elif [ "$BW_Mbps" -ge 1000 ]; then
        _cp_bl="65535"
    elif [ "$BW_Mbps" -ge 100 ]; then
        _cp_bl="32768"
    else
        _cp_bl="10000"
    fi
    if [ "$MEM_TIER" = "low" ]; then
        NETDEV_BACKLOG=$(awk -v b="$_cp_bl" 'BEGIN { printf "%d\n", int(b / 4) }')
    else
        NETDEV_BACKLOG="$_cp_bl"
    fi

    # Profile-specific TCP parameters + loss-aware retries2
    if [ "$PROFILE" = "proxy" ]; then
        TCP_SYN_RETRIES="3"
        TCP_SYNACK_RETRIES="3"
        TCP_FIN_TIMEOUT="20"
        TCP_TW_REUSE="1"
        TCP_KA_TIME="300"
        TCP_KA_INTVL="15"
        TCP_KA_PROBES="3"
        if awk -v b="$BDP_BYTES" 'BEGIN { exit (b <= 16777216) ? 0 : 1 }'; then
            TCP_NOTSENT_LOWAT="131072"
        else
            TCP_NOTSENT_LOWAT="262144"
        fi
        TCP_RETRIES2="8"
        if [ -n "$RTT_LOSS" ] && is_num "$RTT_LOSS"; then
            if awk -v l="$RTT_LOSS" 'BEGIN { exit (l > 15) ? 0 : 1 }'; then
                TCP_RETRIES2="15"
            elif awk -v l="$RTT_LOSS" 'BEGIN { exit (l > 5) ? 0 : 1 }'; then
                TCP_RETRIES2="12"
            elif awk -v l="$RTT_LOSS" 'BEGIN { exit (l > 1) ? 0 : 1 }'; then
                TCP_RETRIES2="10"
            fi
        fi
    else
        TCP_SYN_RETRIES="4"
        TCP_SYNACK_RETRIES="4"
        TCP_FIN_TIMEOUT="30"
        TCP_TW_REUSE="2"
        TCP_KA_TIME="600"
        TCP_KA_INTVL="30"
        TCP_KA_PROBES="3"
        TCP_NOTSENT_LOWAT=""
        TCP_RETRIES2="10"
        if [ -n "$RTT_LOSS" ] && is_num "$RTT_LOSS"; then
            if awk -v l="$RTT_LOSS" 'BEGIN { exit (l > 5) ? 0 : 1 }'; then
                TCP_RETRIES2="15"
            elif awk -v l="$RTT_LOSS" 'BEGIN { exit (l > 1) ? 0 : 1 }'; then
                TCP_RETRIES2="12"
            fi
        fi
    fi

    # Safe UDP memory watermarks
    _cp_ex_udp_hi="0"
    _cp_ex_udp=$(read_sysctl_raw "net.ipv4.udp_mem")
    if [ -n "$_cp_ex_udp" ]; then
        _cp_ex_udp_hi=$(printf '%s' "$_cp_ex_udp" | awk '{print $3}')
    fi
    UDP_MEM=$(calc_udp_mem "$MEM_BYTES" "$MAX_BYTES" "$PAGESIZE" "$MEM_TIER" "${_cp_ex_udp_hi:-0}")

    # Safe conntrack ceiling (max 8% RAM / 350 bytes per entry)
    if [ "$WITH_CONNTRACK" = "1" ]; then
        case "$MEM_TIER" in
            low) _cp_ct="65536" ;;
            medium)
                if awk -v m="$MEM_G" 'BEGIN { exit (m < 1.5) ? 0 : 1 }'; then
                    _cp_ct="131072"
                else
                    _cp_ct="262144"
                fi
                ;;
            high) _cp_ct="524288" ;;
        esac
        _cp_ct_ram_cap=$(awk -v m="$MEM_BYTES" 'BEGIN { printf "%d\n", int((m * 0.08) / 350) }')
        if [ "$_cp_ct_ram_cap" -lt "$_cp_ct" ]; then
            _cp_ct="$_cp_ct_ram_cap"
        fi
        if [ "$_cp_ct" -lt 16384 ]; then
            _cp_ct="16384"
        fi
        CONNTRACK_MAX="$_cp_ct"
        CONNTRACK_HASHSIZE=$(awk -v c="$CONNTRACK_MAX" 'BEGIN { printf "%d\n", int(c / 4) }')
    fi
}

# --- Config rendering ---
emit_sysctl() {
    _es_key="$1"
    _es_val="$2"
    if sysctl_key_exists "$_es_key"; then
        printf '%s = %s\n' "$_es_key" "$_es_val"
    else
        debug "Skipping absent sysctl key: ${_es_key}"
    fi
}

render_sysctl_config() {
    _rsc_bdp_mb=$(awk -v b="$BDP_BYTES" 'BEGIN { printf "%.2f\n", b / 1048576 }')
    cat <<EOF
# =============================================================================
# Auto-generated by TuneTCP v${VERSION} (https://github.com/Michaol/tunetcp)
# Profile: ${PROFILE} | Stack: ${STACK_MODE} | Interface: ${INTERFACE:-auto}
# Inputs: MEM=${MEM_G}GiB (${MEM_TIER}), BW=${BW_Mbps}Mbps, RTT=${RTT_ms}ms, PAGESIZE=${PAGESIZE}
# BDP: ${BDP_BYTES} bytes (~${_rsc_bdp_mb} MB) | Buffer Max: ${MAX_MB_DISPLAY} MB (${MAX_BYTES} bytes)
EOF
    if [ -n "$RTT_TARGET" ]; then
        printf '# RTT Target: %s | Jitter: %s ms | Loss: %s%%\n' "$RTT_TARGET" "${RTT_JITTER:-N/A}" "${RTT_LOSS:-0}"
    fi
    cat <<EOF
# =============================================================================

# --- Congestion Control & Queue Discipline ---
EOF
    if [ "$HAS_BBR" = "1" ] && [ -n "$BBR_ALGO" ]; then
        emit_sysctl "net.core.default_qdisc" "fq"
        emit_sysctl "net.ipv4.tcp_congestion_control" "$BBR_ALGO"
    else
        printf '# BBR not available on this kernel (%s); skipped\n' "$KERNEL_VER"
    fi

    printf '\n# --- Core Socket Buffers (shared by IPv4/IPv6 TCP & UDP) ---\n'
    emit_sysctl "net.core.rmem_default" "$DEF_BUF"
    emit_sysctl "net.core.wmem_default" "$DEF_BUF"
    emit_sysctl "net.core.rmem_max" "$MAX_BYTES"
    emit_sysctl "net.core.wmem_max" "$MAX_BYTES"
    emit_sysctl "net.core.optmem_max" "$OPTMEM_MAX"

    printf '\n# --- TCP Buffers & Core Behavior (IPv4 + IPv6 shared) ---\n'
    emit_sysctl "net.ipv4.tcp_rmem" "4096 131072 ${MAX_BYTES}"
    emit_sysctl "net.ipv4.tcp_wmem" "4096 65536 ${MAX_BYTES}"
    emit_sysctl "net.ipv4.tcp_moderate_rcvbuf" "1"
    emit_sysctl "net.ipv4.tcp_slow_start_after_idle" "0"
    emit_sysctl "net.ipv4.tcp_mtu_probing" "1"
    emit_sysctl "net.ipv4.tcp_window_scaling" "1"
    emit_sysctl "net.ipv4.tcp_timestamps" "1"
    emit_sysctl "net.ipv4.tcp_sack" "1"
    emit_sysctl "net.ipv4.tcp_syncookies" "1"
    emit_sysctl "net.ipv4.tcp_ecn" "2"
    emit_sysctl "net.ipv4.tcp_ecn_fallback" "1"
    emit_sysctl "net.ipv4.tcp_fastopen" "3"
    if [ -n "$TCP_NOTSENT_LOWAT" ]; then
        emit_sysctl "net.ipv4.tcp_notsent_lowat" "$TCP_NOTSENT_LOWAT"
    fi

    printf '\n# --- TCP Connection & Retransmission (%s profile) ---\n' "$PROFILE"
    emit_sysctl "net.ipv4.tcp_retries1" "3"
    emit_sysctl "net.ipv4.tcp_retries2" "$TCP_RETRIES2"
    emit_sysctl "net.ipv4.tcp_syn_retries" "$TCP_SYN_RETRIES"
    emit_sysctl "net.ipv4.tcp_synack_retries" "$TCP_SYNACK_RETRIES"
    emit_sysctl "net.ipv4.tcp_fin_timeout" "$TCP_FIN_TIMEOUT"
    emit_sysctl "net.ipv4.tcp_tw_reuse" "$TCP_TW_REUSE"
    emit_sysctl "net.ipv4.tcp_keepalive_time" "$TCP_KA_TIME"
    emit_sysctl "net.ipv4.tcp_keepalive_intvl" "$TCP_KA_INTVL"
    emit_sysctl "net.ipv4.tcp_keepalive_probes" "$TCP_KA_PROBES"
    emit_sysctl "net.ipv4.tcp_max_tw_buckets" "$MAX_TW_BUCKETS"
    emit_sysctl "net.ipv4.ip_local_port_range" "10000 65535"

    printf '\n# --- Queues & Softirq Budget ---\n'
    emit_sysctl "net.core.somaxconn" "$SOMAXCONN"
    emit_sysctl "net.ipv4.tcp_max_syn_backlog" "$SOMAXCONN"
    emit_sysctl "net.core.netdev_max_backlog" "$NETDEV_BACKLOG"
    emit_sysctl "net.core.netdev_budget" "600"
    emit_sysctl "net.core.netdev_budget_usecs" "8000"

    printf '\n# --- UDP Optimization (QUIC / WireGuard / HTTP3) ---\n'
    emit_sysctl "net.ipv4.udp_rmem_min" "$UDP_BUF_MIN"
    emit_sysctl "net.ipv4.udp_wmem_min" "$UDP_BUF_MIN"
    emit_sysctl "net.ipv4.udp_mem" "$UDP_MEM"

    if [ "$HAS_IPV4" = "1" ]; then
        printf '\n# --- IPv4 Redirect Hardening (rp_filter intentionally untouched) ---\n'
        emit_sysctl "net.ipv4.conf.all.accept_redirects" "0"
        emit_sysctl "net.ipv4.conf.default.accept_redirects" "0"
        emit_sysctl "net.ipv4.conf.all.send_redirects" "0"
    fi

    if [ "$HAS_IPV6" = "1" ]; then
        printf '\n# --- IPv6 Tuning (accept_ra intentionally untouched) ---\n'
        emit_sysctl "net.ipv6.conf.all.accept_redirects" "0"
        emit_sysctl "net.ipv6.conf.default.accept_redirects" "0"
        if sysctl_key_exists "net.ipv6.route.max_size"; then
            _rsc_v6_rm=$(read_sysctl_raw "net.ipv6.route.max_size")
            if [ -n "$_rsc_v6_rm" ] && is_int "$_rsc_v6_rm" && [ "$_rsc_v6_rm" -lt 65536 ]; then
                emit_sysctl "net.ipv6.route.max_size" "2147483647"
            fi
        fi
    fi

    if [ "$WITH_CONNTRACK" = "1" ] && [ "$CONNTRACK_AVAILABLE" = "1" ]; then
        printf '\n# --- Optional Conntrack Tuning (hashsize=%s) ---\n' "$CONNTRACK_HASHSIZE"
        emit_sysctl "net.netfilter.nf_conntrack_max" "$CONNTRACK_MAX"
        emit_sysctl "net.netfilter.nf_conntrack_tcp_timeout_established" "7200"
        emit_sysctl "net.netfilter.nf_conntrack_tcp_timeout_time_wait" "30"
    fi

    if [ "$WITH_VM" = "1" ]; then
        printf '\n# --- Optional File Descriptor & VM Tuning ---\n'
        emit_sysctl "fs.file-max" "$FS_FILE_MAX"
        emit_sysctl "vm.swappiness" "$VM_SWAPPINESS"
        emit_sysctl "vm.dirty_ratio" "15"
        emit_sysctl "vm.dirty_background_ratio" "5"
    fi
}

# --- Conflict scanning & line-only commenting ---
build_conflict_key_list() {
    _bck_keys=""
    for _bck_k in $MANAGED_KEYS; do
        case "$_bck_k" in
            net.netfilter.nf_conntrack_*)
                [ "$WITH_CONNTRACK" = "1" ] && [ "$CONNTRACK_AVAILABLE" = "1" ] || continue
                ;;
            fs.file-max|vm.swappiness|vm.dirty_ratio|vm.dirty_background_ratio)
                [ "$WITH_VM" = "1" ] || continue
                ;;
        esac
        _bck_keys="${_bck_keys} ${_bck_k}"
    done
    printf '%s %s\n' "$_bck_keys" "$LEGACY_KEYS"
}

find_conflict_lines() {
    _fcl_file="$1"
    _fcl_keys="$2"
    [ -f "$_fcl_file" ] || return 0
    awk -v keys="$_fcl_keys" '
        BEGIN {
            n = split(keys, k, " ")
            for (i = 1; i <= n; i++) want[k[i]] = 1
        }
        {
            line = $0
            if (line ~ /^[[:space:]]*(#|$|;)/) next
            eq = index(line, "=")
            if (eq == 0) next
            key = substr(line, 1, eq - 1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
            if (key in want) {
                printf "%d:%s\n", NR, line
            }
        }
    ' "$_fcl_file"
}

list_sysctl_files_to_scan() {
    _lsf_seen=""
    if [ -f /etc/sysctl.conf ]; then
        _lsf_real=$(readlink -f /etc/sysctl.conf 2>/dev/null || echo "/etc/sysctl.conf")
        _lsf_seen="$_lsf_real"
        printf '/etc/sysctl.conf\n'
    fi
    if [ -d /etc/sysctl.d ]; then
        _lsf_target_real=$(readlink -f "$SYSCTL_TARGET" 2>/dev/null || echo "$SYSCTL_TARGET")
        for _lsf_f in /etc/sysctl.d/*.conf; do
            [ -f "$_lsf_f" ] || continue
            _lsf_real=$(readlink -f "$_lsf_f" 2>/dev/null || echo "$_lsf_f")
            [ "$_lsf_real" = "$_lsf_target_real" ] && continue
            case " $_lsf_seen " in
                *" $_lsf_real "*) continue ;;
            esac
            _lsf_seen="${_lsf_seen} ${_lsf_real}"
            printf '%s\n' "$_lsf_f"
        done
    fi
}

comment_conflicts_in_file() {
    _ccf_file="$1"
    _ccf_keys="$2"
    _ccf_hits=$(find_conflict_lines "$_ccf_file" "$_ccf_keys")
    [ -n "$_ccf_hits" ] || return 0

    if [ "$DRY_RUN" = "1" ]; then
        note "Dry-run: would comment conflicting lines in ${_ccf_file}:"
        printf '%s\n' "$_ccf_hits" | while IFS= read -r _ccf_line; do
            printf '    %s\n' "$_ccf_line" >&2
        done
        return 0
    fi

    _ccf_bdir="${BACKUP_DIR}/${BACKUP_TS}"
    mkdir -p "$_ccf_bdir" || bad "Cannot create backup directory ${_ccf_bdir}"
    _ccf_bname=$(printf '%s' "$_ccf_file" | tr '/' '_')
    _ccf_bpath="${_ccf_bdir}/${_ccf_bname}"
    cp -a "$_ccf_file" "$_ccf_bpath" || bad "Failed to backup ${_ccf_file}"
    SAVED_BACKUP_LIST="${SAVED_BACKUP_LIST}${_ccf_file}|${_ccf_bpath};"

    _ccf_tmp=$(mktemp) || bad "Failed to create temp file"
    TMP_FILES="${TMP_FILES} ${_ccf_tmp}"
    awk -v keys="$_ccf_keys" -v marker="$DISABLED_MARKER" '
        BEGIN {
            n = split(keys, k, " ")
            for (i = 1; i <= n; i++) want[k[i]] = 1
        }
        {
            line = $0
            if (line ~ /^[[:space:]]*(#|$|;)/) { print line; next }
            eq = index(line, "=")
            if (eq == 0) { print line; next }
            key = substr(line, 1, eq - 1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
            if (key in want) {
                print marker line
            } else {
                print line
            }
        }
    ' "$_ccf_file" > "$_ccf_tmp"
    cat "$_ccf_tmp" > "$_ccf_file" || bad "Failed to update ${_ccf_file}"
    rm -f "$_ccf_tmp" 2>/dev/null || true
    ok "Commented conflicting lines in ${_ccf_file} (backup: ${_ccf_bpath})"
}

scan_readonly_conflicts() {
    _src_keys="$1"
    for _src_dir in /usr/local/lib/sysctl.d /usr/lib/sysctl.d /lib/sysctl.d /run/sysctl.d; do
        [ -d "$_src_dir" ] || continue
        for _src_f in "$_src_dir"/*.conf; do
            [ -f "$_src_f" ] || continue
            _src_hits=$(find_conflict_lines "$_src_f" "$_src_keys")
            if [ -n "$_src_hits" ]; then
                debug "Read-only file has overridden keys: ${_src_f}"
            fi
        done
    done
}

# --- Multi-queue safe tc qdisc management ---
get_root_qdisc_kind() {
    _grq_iface="$1"
    if ! command -v tc >/dev/null 2>&1 || [ -z "$_grq_iface" ]; then
        return 0
    fi
    tc qdisc show dev "$_grq_iface" 2>/dev/null | awk '$1=="qdisc" && $4=="root" {print $2; exit}'
}

apply_tc_qdisc() {
    _atq_iface="$1"
    if [ -z "$_atq_iface" ] || ! command -v tc >/dev/null 2>&1; then
        return 0
    fi
    _atq_root=$(get_root_qdisc_kind "$_atq_iface")
    if [ "$TX_QUEUES" -gt 1 ]; then
        case "$_atq_root" in
            mq|mqprio)
                ok "Preserving multi-queue root qdisc '${_atq_root}' on ${_atq_iface} (${TX_QUEUES} TX queues)"
                _atq_i=1
                while [ "$_atq_i" -le "$TX_QUEUES" ]; do
                    _atq_child=$(tc qdisc show dev "$_atq_iface" 2>/dev/null | awk -v p=":${_atq_i}" '$1=="qdisc" && ($4=="parent" && $5==p) {print $2; exit}')
                    if [ -n "$_atq_child" ] && [ "$_atq_child" != "fq" ]; then
                        tc qdisc replace dev "$_atq_iface" parent ":${_atq_i}" fq 2>/dev/null || \
                            warn "Failed to attach fq to ${_atq_iface} parent :${_atq_i}"
                    fi
                    _atq_i=$((_atq_i + 1))
                done
                ;;
            *)
                note "Restoring multi-queue root qdisc 'mq' on ${_atq_iface} (${TX_QUEUES} TX queues)"
                if tc qdisc replace dev "$_atq_iface" root mq 2>/dev/null; then
                    ok "Applied mq root qdisc with default_qdisc=fq on ${_atq_iface}"
                else
                    warn "Failed to restore mq qdisc on ${_atq_iface}"
                fi
                ;;
        esac
    else
        if [ "$_atq_root" = "fq" ]; then
            ok "Interface ${_atq_iface} already uses fq qdisc"
        elif tc qdisc replace dev "$_atq_iface" root fq 2>/dev/null; then
            ok "Applied fq qdisc on ${_atq_iface}"
        else
            warn "Failed to apply fq qdisc on ${_atq_iface}"
        fi
    fi
}

# --- Sysctl application ---
apply_sysctl_settings() {
    note "Applying sysctl configuration..."
    if sysctl --system >/dev/null 2>&1; then
        ok "Applied sysctl settings via sysctl --system"
        return 0
    fi
    if sysctl -e -p "$SYSCTL_TARGET" >/dev/null 2>&1; then
        ok "Applied ${SYSCTL_TARGET} via sysctl -e -p"
        return 0
    fi
    warn "Some sysctl keys failed to apply; inspect with: sysctl -p ${SYSCTL_TARGET}"
}

reset_legacy_runtime_keys() {
    for _rlr_key in net.ipv4.tcp_abort_on_overflow net.ipv4.tcp_fastopen_connect; do
        if sysctl_key_exists "$_rlr_key"; then
            _rlr_val=$(read_sysctl_raw "$_rlr_key")
            if [ "$_rlr_val" = "1" ]; then
                sysctl -w "${_rlr_key}=0" >/dev/null 2>&1 || true
                ok "Reset legacy ${_rlr_key} to 0"
            fi
        fi
    done
}

# --- Optional modules with persistence ---
apply_conntrack_hashsize() {
    if [ "$WITH_CONNTRACK" != "1" ] || [ "$CONNTRACK_AVAILABLE" != "1" ]; then
        return 0
    fi
    if [ -w /sys/module/nf_conntrack/parameters/hashsize ]; then
        printf '%s\n' "$CONNTRACK_HASHSIZE" > /sys/module/nf_conntrack/parameters/hashsize 2>/dev/null || \
            warn "Failed to update live nf_conntrack hashsize"
    fi
    if [ -d /etc/modprobe.d ]; then
        printf 'options nf_conntrack hashsize=%s\n' "$CONNTRACK_HASHSIZE" > "$CONNTRACK_MODPROBE_TARGET" || \
            warn "Failed to write ${CONNTRACK_MODPROBE_TARGET}"
        ok "Persisted conntrack hashsize=${CONNTRACK_HASHSIZE} in ${CONNTRACK_MODPROBE_TARGET}"
    fi
}

apply_rps_xps_script_content() {
    _arx_iface="$1"
    _arx_cpus="$2"
    _arx_rxq="$3"
    _arx_rps_mask=$(awk -v c="$_arx_cpus" '
        BEGIN {
            if (c > 8) c = 8
            val = 1
            for (i = 0; i < c; i++) val = val * 2
            printf "%x\n", val - 1
        }
    ')
    _arx_flows=$((_arx_cpus * 4096))
    _arx_flow_cnt="$_arx_flows"
    if [ "$_arx_rxq" -gt 0 ]; then
        _arx_flow_cnt=$((_arx_flows / _arx_rxq))
    fi
    cat <<EOF
#!/bin/sh
# Generated by TuneTCP v${VERSION}
IFACE="${_arx_iface}"
[ -d "/sys/class/net/\${IFACE}/queues" ] || exit 0
for rxq in "/sys/class/net/\${IFACE}/queues"/rx-*/rps_cpus; do
    [ -w "\$rxq" ] && echo "${_arx_rps_mask}" > "\$rxq" 2>/dev/null || true
done
[ -w /proc/sys/net/core/rps_sock_flow_entries ] && echo "${_arx_flows}" > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || true
for rxf in "/sys/class/net/\${IFACE}/queues"/rx-*/rps_flow_cnt; do
    [ -w "\$rxf" ] && echo "${_arx_flow_cnt}" > "\$rxf" 2>/dev/null || true
done
EOF
    _arx_idx=0
    while [ "$_arx_idx" -lt "$TX_QUEUES" ]; do
        _arx_cpu=$((_arx_idx % _arx_cpus))
        _arx_xmask=$(calc_xps_mask "$_arx_cpu")
        # shellcheck disable=SC2016
        printf '[ -w "/sys/class/net/${IFACE}/queues/tx-%s/xps_cpus" ] && echo "%s" > "/sys/class/net/${IFACE}/queues/tx-%s/xps_cpus" 2>/dev/null || true\n' \
            "$_arx_idx" "$_arx_xmask" "$_arx_idx"
        _arx_idx=$((_arx_idx + 1))
    done
}

apply_rps_xps() {
    if [ "$WITH_RPS" != "1" ]; then
        return 0
    fi
    if [ "$CPU_CORES" -le 1 ] || [ -z "$INTERFACE" ]; then
        note "Single CPU or unknown interface; skipping RPS/XPS"
        return 0
    fi
    if [ "$RX_QUEUES" -le 1 ]; then
        warn "Interface ${INTERFACE} has ${RX_QUEUES} RX queue (likely virtualized single-queue NIC); applying RPS as requested, benchmark to verify no regression"
    fi

    _ar_script="${STATE_DIR}/apply-rps.sh"
    mkdir -p "$STATE_DIR" || bad "Cannot create ${STATE_DIR}"
    apply_rps_xps_script_content "$INTERFACE" "$CPU_CORES" "$RX_QUEUES" > "$_ar_script"
    chmod 0755 "$_ar_script"
    sh "$_ar_script" || warn "RPS/XPS script returned non-zero"
    RPS_CONFIGURED=1

    if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
        cat > "$RPS_SYSTEMD_UNIT" <<EOF
[Unit]
Description=TuneTCP RPS/RFS/XPS persistence
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${_ar_script}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload 2>/dev/null || true
        systemctl enable tunetcp-rps.service 2>/dev/null || true
        ok "Persisted RPS/XPS via ${RPS_SYSTEMD_UNIT}"
    elif [ -d /etc/local.d ]; then
        cp -a "$_ar_script" "$RPS_OPENRC_SCRIPT"
        chmod 0755 "$RPS_OPENRC_SCRIPT"
        ok "Persisted RPS/XPS via ${RPS_OPENRC_SCRIPT}"
    else
        warn "No systemd/OpenRC detected; RPS/XPS applied live only (${_ar_script})"
    fi
}

persist_bbr_module() {
    if [ "$HAS_BBR" = "1" ] && [ -n "$BBR_ALGO" ] && [ -d /etc/modules-load.d ]; then
        _pbm_mod="tcp_${BBR_ALGO}"
        printf '%s\n' "$_pbm_mod" > "$MODULES_LOAD_TARGET" 2>/dev/null || true
    fi
}

# --- Snapshot & uninstall ---
save_state_snapshot() {
    mkdir -p "$STATE_DIR" || bad "Cannot create ${STATE_DIR}"
    _sss_tmp=$(mktemp) || bad "Failed to create state temp file"
    TMP_FILES="${TMP_FILES} ${_sss_tmp}"
    {
        printf 'TUNETCP_VERSION=%s\n' "$VERSION"
        printf 'TUNETCP_TIMESTAMP=%s\n' "$BACKUP_TS"
        printf 'TUNETCP_IFACE=%s\n' "$INTERFACE"
        printf 'TUNETCP_ORIG_QDISC=%s\n' "$SAVED_QDISC"
        printf 'TUNETCP_BACKUPS=%s\n' "$SAVED_BACKUP_LIST"
        for _sss_key in $MANAGED_KEYS; do
            if sysctl_key_exists "$_sss_key"; then
                _sss_val=$(read_sysctl_raw "$_sss_key")
                if [ -n "$_sss_val" ]; then
                    printf 'SYSCTL:%s=%s\n' "$_sss_key" "$_sss_val"
                fi
            fi
        done
    } > "$_sss_tmp"
    install -m 0600 "$_sss_tmp" "$STATE_FILE" || bad "Failed to save state snapshot"
    rm -f "$_sss_tmp" 2>/dev/null || true
    ok "Saved pre-change snapshot: ${STATE_FILE}"
}

do_uninstall() {
    require_root
    note "Uninstalling TuneTCP configuration..."

    _du_iface=""
    _du_orig_qdisc=""
    _du_backups=""
    if [ -f "$STATE_FILE" ]; then
        _du_iface=$(awk -F= '/^TUNETCP_IFACE=/ {sub(/^[^=]+=/,""); print; exit}' "$STATE_FILE")
        _du_orig_qdisc=$(awk -F= '/^TUNETCP_ORIG_QDISC=/ {sub(/^[^=]+=/,""); print; exit}' "$STATE_FILE")
        _du_backups=$(awk -F= '/^TUNETCP_BACKUPS=/ {sub(/^[^=]+=/,""); print; exit}' "$STATE_FILE")
    fi

    # 1. Remove TuneTCP generated files
    for _du_f in "$SYSCTL_TARGET" "$MODULES_LOAD_TARGET" "$CONNTRACK_MODPROBE_TARGET" "$RPS_OPENRC_SCRIPT"; do
        if [ -f "$_du_f" ]; then
            rm -f "$_du_f" && ok "Removed ${_du_f}"
        fi
    done
    if [ -f "$RPS_SYSTEMD_UNIT" ]; then
        systemctl disable tunetcp-rps.service 2>/dev/null || true
        rm -f "$RPS_SYSTEMD_UNIT"
        systemctl daemon-reload 2>/dev/null || true
        ok "Removed ${RPS_SYSTEMD_UNIT}"
    fi

    # 2. Restore backed up files (or strip marker)
    if [ -n "$_du_backups" ]; then
        _du_rest="$_du_backups"
        while [ -n "$_du_rest" ]; do
            _du_pair=$(printf '%s' "$_du_rest" | cut -d';' -f1)
            case "$_du_rest" in
                *\;*) _du_rest=$(printf '%s' "$_du_rest" | cut -d';' -f2-) ;;
                *)    _du_rest="" ;;
            esac
            [ -n "$_du_pair" ] || continue
            _du_orig=$(printf '%s' "$_du_pair" | cut -d'|' -f1)
            _du_bak=$(printf '%s' "$_du_pair" | cut -d'|' -f2)
            if [ -n "$_du_orig" ] && [ -n "$_du_bak" ] && [ -f "$_du_bak" ]; then
                cp -a "$_du_bak" "$_du_orig" && ok "Restored ${_du_orig} from ${_du_bak}"
            fi
        done
    else
        for _du_cf in $(list_sysctl_files_to_scan); do
            if grep -qF "$DISABLED_MARKER" "$_du_cf" 2>/dev/null; then
                _du_tmp=$(mktemp) || continue
                TMP_FILES="${TMP_FILES} ${_du_tmp}"
                sed "s/^# \[TuneTCP-disabled\] //" "$_du_cf" > "$_du_tmp"
                cat "$_du_tmp" > "$_du_cf" && ok "Re-enabled TuneTCP-commented lines in ${_du_cf}"
                rm -f "$_du_tmp" 2>/dev/null || true
            fi
        done
    fi

    # 3. Replay saved runtime sysctl values
    if [ -f "$STATE_FILE" ]; then
        grep '^SYSCTL:' "$STATE_FILE" | while IFS= read -r _du_line; do
            _du_kv=$(printf '%s' "$_du_line" | sed 's/^SYSCTL://')
            _du_k=$(printf '%s' "$_du_kv" | cut -d'=' -f1)
            _du_v=$(printf '%s' "$_du_kv" | cut -d'=' -f2-)
            if sysctl_key_exists "$_du_k"; then
                sysctl -w "${_du_k}=${_du_v}" >/dev/null 2>&1 || true
            fi
        done
        ok "Restored runtime sysctl values from snapshot"
    else
        warn "No snapshot found at ${STATE_FILE}; reloading system sysctl files only"
        sysctl --system >/dev/null 2>&1 || true
    fi

    # 4. Restore original qdisc (never hardcode pfifo_fast)
    if [ -n "$_du_iface" ] && [ -n "$_du_orig_qdisc" ] && command -v tc >/dev/null 2>&1; then
        if tc qdisc replace dev "$_du_iface" root "$_du_orig_qdisc" 2>/dev/null; then
            ok "Restored qdisc '${_du_orig_qdisc}' on ${_du_iface}"
        else
            warn "Could not restore qdisc '${_du_orig_qdisc}' on ${_du_iface}"
        fi
    fi

    # 5. Cleanup state directory
    if [ -d "$STATE_DIR" ]; then
        rm -rf "$STATE_DIR" && ok "Removed state directory ${STATE_DIR}"
    fi
    ok "TuneTCP uninstall completed"
    exit 0
}

# --- Read-only status view ---
show_status() {
    detect_pagesize
    detect_cpu_cores
    detect_default_iface
    detect_queues
    detect_ip_stack
    detect_kernel_and_bbr 0
    detect_conntrack
    _ss_mem=$(get_mem_gib)
    get_mem_tier "$_ss_mem"

    printf '==== [ TuneTCP v%s Status (read-only) ] ====\n' "$VERSION"
    printf '  Kernel          : %s\n' "$(uname -r 2>/dev/null || echo unknown)"
    printf '  CPU / RAM / PG  : %s cores / %s GiB (%s) / %s B\n' "$CPU_CORES" "$_ss_mem" "$MEM_TIER" "$PAGESIZE"
    printf '  Stack / Iface   : %s / %s (RX=%s, TX=%s)\n' "$STACK_MODE" "${INTERFACE:-none}" "$RX_QUEUES" "$TX_QUEUES"
    printf '  BBR Support     : %s\n' "$BBR_LABEL"
    printf '  Active CCA/QD   : %s / %s\n' \
        "$(read_sysctl_raw net.ipv4.tcp_congestion_control)" \
        "$(read_sysctl_raw net.core.default_qdisc)"
    if [ -n "$INTERFACE" ] && command -v tc >/dev/null 2>&1; then
        printf '  Root Qdisc      : %s\n' "$(tc qdisc show dev "$INTERFACE" 2>/dev/null | head -n 1)"
    fi
    printf '  rmem/wmem def   : %s / %s\n' \
        "$(read_sysctl_raw net.core.rmem_default)" \
        "$(read_sysctl_raw net.core.wmem_default)"
    printf '  rmem/wmem max   : %s / %s\n' \
        "$(read_sysctl_raw net.core.rmem_max)" \
        "$(read_sysctl_raw net.core.wmem_max)"
    printf '  tcp_rmem        : %s\n' "$(read_sysctl_raw net.ipv4.tcp_rmem)"
    printf '  tcp_wmem        : %s\n' "$(read_sysctl_raw net.ipv4.tcp_wmem)"
    printf '  udp_mem         : %s\n' "$(read_sysctl_raw net.ipv4.udp_mem)"
    printf '  tcp_ecn/tfo     : %s / %s\n' \
        "$(read_sysctl_raw net.ipv4.tcp_ecn)" \
        "$(read_sysctl_raw net.ipv4.tcp_fastopen)"
    printf '  syn/retries2    : %s / %s\n' \
        "$(read_sysctl_raw net.ipv4.tcp_syn_retries)" \
        "$(read_sysctl_raw net.ipv4.tcp_retries2)"
    if [ "$HAS_IPV6" = "1" ] && sysctl_key_exists "net.ipv6.route.max_size"; then
        printf '  ipv6.route.max  : %s\n' "$(read_sysctl_raw net.ipv6.route.max_size)"
    fi
    if [ "$CONNTRACK_AVAILABLE" = "1" ]; then
        _ss_hs=$(cat /sys/module/nf_conntrack/parameters/hashsize 2>/dev/null || echo "N/A")
        printf '  conntrack       : %s / max %s (hashsize=%s)\n' \
            "$(read_sysctl_raw net.netfilter.nf_conntrack_count)" \
            "$(read_sysctl_raw net.netfilter.nf_conntrack_max)" \
            "$_ss_hs"
    else
        printf '  conntrack       : not loaded\n'
    fi
    printf '  Config File     : %s (%s)\n' "$SYSCTL_TARGET" "$([ -f "$SYSCTL_TARGET" ] && echo present || echo absent)"
    printf '  Snapshot File   : %s (%s)\n' "$STATE_FILE" "$([ -f "$STATE_FILE" ] && echo present || echo absent)"
    exit 0
}

# --- CLI parsing ---
parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -m|--mem)
                require_opt_arg "$1" "$#"
                MEM_G="$2"
                shift 2
                ;;
            -b|--bw)
                require_opt_arg "$1" "$#"
                BW_Mbps="$2"
                shift 2
                ;;
            -r|--rtt)
                require_opt_arg "$1" "$#"
                RTT_ms="$2"
                shift 2
                ;;
            --max-mb)
                require_opt_arg "$1" "$#"
                MAX_MB_OVERRIDE="$2"
                shift 2
                ;;
            -t|--target)
                require_opt_arg "$1" "$#"
                TARGET_IP="$2"
                shift 2
                ;;
            -p|--profile)
                require_opt_arg "$1" "$#"
                PROFILE="$2"
                shift 2
                ;;
            --with-conntrack)
                WITH_CONNTRACK=1
                shift
                ;;
            --with-rps)
                WITH_RPS=1
                shift
                ;;
            --with-vm)
                WITH_VM=1
                shift
                ;;
            -y|--yes)
                SKIP_CONFIRM=1
                shift
                ;;
            --dry-run)
                DRY_RUN=1
                shift
                ;;
            --uninstall)
                DO_UNINSTALL=1
                shift
                ;;
            --status)
                DO_STATUS=1
                shift
                ;;
            -d|--debug)
                DEBUG=1
                export DEBUG
                shift
                ;;
            -v|--version)
                show_version
                ;;
            -h|--help)
                show_help
                ;;
            *)
                bad "Unknown option: $1 (use -h for help)"
                ;;
        esac
    done
}

# --- Interactive confirmation with re-validation ---
interactive_confirm() {
    while :; do
        get_mem_tier "$MEM_G"
        printf '\n%s\n' '--------------------------------------------------' >&2
        printf '1. Memory      : %s GiB (tier: %s)\n' "$MEM_G" "$MEM_TIER" >&2
        printf '2. Bandwidth   : %s Mbps\n' "$BW_Mbps" >&2
        printf '3. RTT Latency : %s ms\n' "$RTT_ms" >&2
        printf '4. Profile     : %s\n' "$PROFILE" >&2
        printf '5. Max Bucket  : %s\n' "${MAX_MB_OVERRIDE:-auto}" >&2
        printf '%s\n' '--------------------------------------------------' >&2
        printf 'Press [Enter] to apply, [1-5] to edit, [q] to quit: ' >&2
        read -r _ic_choice </dev/tty || _ic_choice=""

        case "$_ic_choice" in
            "")
                validate_params
                MEM_BYTES=""
                return 0
                ;;
            1)
                printf 'New memory (GiB) [%s]: ' "$MEM_G" >&2
                read -r _ic_v </dev/tty || _ic_v=""
                if [ -n "$_ic_v" ]; then
                    if is_num "$_ic_v" && awk -v m="$_ic_v" 'BEGIN { exit (m >= 0.1 && m <= 1024) ? 0 : 1 }'; then
                        MEM_G="$_ic_v"
                        MEM_BYTES=""
                    else
                        warn "Invalid memory '${_ic_v}' (0.1-1024 GiB)"
                    fi
                fi
                ;;
            2)
                printf 'New bandwidth (Mbps) [%s]: ' "$BW_Mbps" >&2
                read -r _ic_v </dev/tty || _ic_v=""
                if [ -n "$_ic_v" ]; then
                    if is_int "$_ic_v" && [ "$_ic_v" -ge 1 ] && [ "$_ic_v" -le 100000 ]; then
                        BW_Mbps="$_ic_v"
                    else
                        warn "Invalid bandwidth '${_ic_v}' (1-100000 Mbps)"
                    fi
                fi
                ;;
            3)
                printf 'New RTT (ms) [%s]: ' "$RTT_ms" >&2
                read -r _ic_v </dev/tty || _ic_v=""
                if [ -n "$_ic_v" ]; then
                    if is_num "$_ic_v" && awk -v r="$_ic_v" 'BEGIN { exit (r >= 1 && r <= 10000) ? 0 : 1 }'; then
                        RTT_ms="$_ic_v"
                        RTT_JITTER=""
                        RTT_LOSS=""
                    else
                        warn "Invalid RTT '${_ic_v}' (1-10000 ms)"
                    fi
                fi
                ;;
            4)
                printf 'New profile (balanced|proxy) [%s]: ' "$PROFILE" >&2
                read -r _ic_v </dev/tty || _ic_v=""
                case "$_ic_v" in
                    balanced|proxy) PROFILE="$_ic_v" ;;
                    "") ;;
                    *) warn "Invalid profile '${_ic_v}'" ;;
                esac
                ;;
            5)
                printf 'Max buffer bucket (auto|4|8|16|32|64) [%s]: ' "${MAX_MB_OVERRIDE:-auto}" >&2
                read -r _ic_v </dev/tty || _ic_v=""
                case "$_ic_v" in
                    auto) MAX_MB_OVERRIDE="" ;;
                    4|8|16|32|64) MAX_MB_OVERRIDE="$_ic_v" ;;
                    "") ;;
                    *) warn "Invalid bucket '${_ic_v}'" ;;
                esac
                ;;
            q|Q)
                note "Cancelled by user."
                exit 0
                ;;
            *)
                warn "Invalid choice '${_ic_choice}'"
                ;;
        esac
    done
}

# --- Main flow ---
main() {
    parse_args "$@"
    check_requirements

    if [ "$DO_STATUS" = "1" ]; then
        show_status
    fi
    if [ "$DO_UNINSTALL" = "1" ]; then
        do_uninstall
    fi

    if [ "$DRY_RUN" != "1" ]; then
        require_root
        if [ ! -d /etc/sysctl.d ]; then
            mkdir -p /etc/sysctl.d || bad "Cannot create /etc/sysctl.d"
        fi
    elif [ "$(id -u)" -ne 0 ]; then
        warn "Running --dry-run as non-root; some /proc or /etc checks may be limited"
    fi

    # Read-only detection stage
    detect_pagesize
    detect_cpu_cores
    detect_default_iface
    detect_queues
    detect_ip_stack
    if [ "$DRY_RUN" = "1" ]; then
        detect_kernel_and_bbr 0
    else
        detect_kernel_and_bbr 1
    fi
    detect_conntrack

    if [ -z "$MEM_G" ]; then
        MEM_G=$(get_mem_gib)
    fi
    get_mem_tier "$MEM_G"

    if [ -z "$RTT_ms" ]; then
        detect_rtt
    fi

    validate_params

    if [ "$SKIP_CONFIRM" != "1" ]; then
        if [ -r /dev/tty ]; then
            interactive_confirm
        else
            warn "No TTY available; proceeding with current parameters (use -y to silence)"
        fi
    fi

    calculate_params

    if [ "$WITH_CONNTRACK" = "1" ] && [ "$CONNTRACK_AVAILABLE" != "1" ]; then
        warn "--with-conntrack requested, but nf_conntrack is not loaded; skipping (TuneTCP will not force-load it)"
    fi

    _m_keys=$(build_conflict_key_list)
    _m_tmp=$(mktemp) || bad "Failed to create temp file"
    TMP_FILES="${TMP_FILES} ${_m_tmp}"
    render_sysctl_config > "$_m_tmp"

    if ! grep -Eq '^[a-zA-Z0-9_.-]+[[:space:]]*=[[:space:]]*.*$' "$_m_tmp"; then
        bad "Generated sysctl config is empty or invalid"
    fi

    # Strict read-only dry-run exit point
    if [ "$DRY_RUN" = "1" ]; then
        note "Dry-run mode: NO files, modules, sysctls, or qdiscs were modified."
        for _m_cf in $(list_sysctl_files_to_scan); do
            comment_conflicts_in_file "$_m_cf" "$_m_keys"
        done
        scan_readonly_conflicts "$_m_keys"
        printf '\n# --- Planned %s ---\n' "$SYSCTL_TARGET"
        cat "$_m_tmp"
        printf '\n# --- Planned Actions ---\n'
        printf '#   qdisc    : %s (iface=%s, tx_queues=%s)\n' \
            "$([ "$TX_QUEUES" -gt 1 ] && echo "preserve/restore mq + fq" || echo "fq")" \
            "${INTERFACE:-none}" "$TX_QUEUES"
        if [ "$HAS_BBR" = "1" ] && [ -n "$BBR_ALGO" ]; then
            printf '#   module   : %s (tcp_%s)\n' "$MODULES_LOAD_TARGET" "$BBR_ALGO"
        fi
        if [ "$WITH_CONNTRACK" = "1" ] && [ "$CONNTRACK_AVAILABLE" = "1" ]; then
            printf '#   conntrack: max=%s hashsize=%s (%s)\n' "$CONNTRACK_MAX" "$CONNTRACK_HASHSIZE" "$CONNTRACK_MODPROBE_TARGET"
        fi
        if [ "$WITH_RPS" = "1" ]; then
            printf '#   rps/xps  : enabled with 1:1 XPS mapping\n'
        fi
        return 0
    fi

    # Snapshot before any mutation
    BACKUP_TS=$(date +%Y%m%d-%H%M%S)
    SAVED_QDISC=$(get_root_qdisc_kind "$INTERFACE")

    for _m_cf in $(list_sysctl_files_to_scan); do
        comment_conflicts_in_file "$_m_cf" "$_m_keys"
    done
    scan_readonly_conflicts "$_m_keys"

    save_state_snapshot
    install -m 0644 "$_m_tmp" "$SYSCTL_TARGET" || bad "Failed to write ${SYSCTL_TARGET}"
    ok "Wrote ${SYSCTL_TARGET}"

    persist_bbr_module
    apply_sysctl_settings
    reset_legacy_runtime_keys
    apply_tc_qdisc "$INTERFACE"
    apply_conntrack_hashsize
    apply_rps_xps

    # Summary verification
    _m_cca=$(read_sysctl_raw "net.ipv4.tcp_congestion_control")
    if [ "$HAS_BBR" = "1" ] && [ -n "$BBR_ALGO" ] && [ "$_m_cca" != "$BBR_ALGO" ]; then
        warn "Expected tcp_congestion_control=${BBR_ALGO}, got ${_m_cca:-unknown}"
    fi

    printf '\n==== [ TuneTCP v%s Applied ] ====\n' "$VERSION"
    printf '  Profile / Stack : %s / %s\n' "$PROFILE" "$STACK_MODE"
    printf '  Mem / Tier / PG : %s GiB (%s) / %s B\n' "$MEM_G" "$MEM_TIER" "$PAGESIZE"
    printf '  BW / RTT / Max  : %s Mbps / %s ms / %s MB\n' "$BW_Mbps" "$RTT_ms" "$MAX_MB_DISPLAY"
    if [ -n "$RTT_TARGET" ]; then
        printf '  RTT Probe       : %s (jitter=%s ms, loss=%s%%)\n' "$RTT_TARGET" "${RTT_JITTER:-N/A}" "${RTT_LOSS:-0}"
    fi
    printf '  Active CCA / QD : %s (%s) / %s\n' "$_m_cca" "$BBR_LABEL" "$(read_sysctl_raw net.core.default_qdisc)"
    printf '  tcp_rmem        : %s\n' "$(read_sysctl_raw net.ipv4.tcp_rmem)"
    printf '  tcp_wmem        : %s\n' "$(read_sysctl_raw net.ipv4.tcp_wmem)"
    printf '  udp_mem         : %s\n' "$(read_sysctl_raw net.ipv4.udp_mem)"
    printf '  ecn / tfo / r2  : %s / %s / %s\n' \
        "$(read_sysctl_raw net.ipv4.tcp_ecn)" \
        "$(read_sysctl_raw net.ipv4.tcp_fastopen)" \
        "$(read_sysctl_raw net.ipv4.tcp_retries2)"
    if [ -n "$INTERFACE" ] && command -v tc >/dev/null 2>&1; then
        printf '  Iface Qdisc     : %s\n' "$(tc qdisc show dev "$INTERFACE" 2>/dev/null | head -n 1)"
    fi
    printf '  RPS/XPS         : %s\n' "$([ "$RPS_CONFIGURED" = "1" ] && echo enabled || echo skipped)"
    printf '  Snapshot        : %s\n' "$STATE_FILE"
    printf '  Uninstall       : %s --uninstall\n' "$0"
    printf '=================================\n'
}

if [ "${TUNETCP_SOURCE_ONLY:-0}" != "1" ]; then
    main "$@"
fi
