#!/bin/sh
# shellcheck disable=SC2034
set -eu

# Unit & regression tests for TuneTCP v3.0.0 (POSIX sh)
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR}/.." && pwd)
TUNETCP="${REPO_DIR}/tunetcp.sh"

PASS=0
FAIL=0

assert_eq() {
    _ae_name="$1"
    _ae_expected="$2"
    _ae_actual="$3"
    if [ "$_ae_expected" = "$_ae_actual" ]; then
        PASS=$((PASS + 1))
        printf '[PASS] %s\n' "$_ae_name"
    else
        FAIL=$((FAIL + 1))
        printf '[FAIL] %s: expected="%s" actual="%s"\n' "$_ae_name" "$_ae_expected" "$_ae_actual" >&2
    fi
}

assert_true() {
    _at_name="$1"
    shift
    if "$@"; then
        PASS=$((PASS + 1))
        printf '[PASS] %s\n' "$_at_name"
    else
        FAIL=$((FAIL + 1))
        printf '[FAIL] %s\n' "$_at_name" >&2
    fi
}

assert_false() {
    _af_name="$1"
    shift
    if "$@"; then
        FAIL=$((FAIL + 1))
        printf '[FAIL] %s (expected false)\n' "$_af_name" >&2
    else
        PASS=$((PASS + 1))
        printf '[PASS] %s\n' "$_af_name"
    fi
}

# Source functions without executing main
TUNETCP_SOURCE_ONLY=1
export TUNETCP_SOURCE_ONLY
# shellcheck source=../tunetcp.sh disable=SC1091,SC2034
. "$TUNETCP"

# 1. Memory tier tests (calibrated against real KVM MemTotal)
get_mem_tier "0.40"; assert_eq "tier 0.40 GiB (512MB VM)" "low" "$MEM_TIER"
get_mem_tier "0.74"; assert_eq "tier 0.74 GiB" "low" "$MEM_TIER"
get_mem_tier "0.93"; assert_eq "tier 0.93 GiB (1GB VM)" "medium" "$MEM_TIER"
get_mem_tier "0.94"; assert_eq "tier 0.94 GiB (1GB VM alt)" "medium" "$MEM_TIER"
get_mem_tier "1.92"; assert_eq "tier 1.92 GiB (2GB VM)" "medium" "$MEM_TIER"
get_mem_tier "3.80"; assert_eq "tier 3.80 GiB (4GB VM)" "high" "$MEM_TIER"
get_mem_tier "8.00"; assert_eq "tier 8.00 GiB" "high" "$MEM_TIER"

# 2. WARP / proxy IP detection
assert_true  "warp ipv4 104.28.193.26" is_warp_or_proxy_ip "104.28.193.26"
assert_true  "warp ipv6 2a09:bac5:a4cf:183c::26a:64" is_warp_or_proxy_ip "2a09:bac5:a4cf:183c::26a:64"
assert_true  "warp internal 172.16.0.2" is_warp_or_proxy_ip "172.16.0.2"
assert_false "native ipv4 203.0.113.10" is_warp_or_proxy_ip "203.0.113.10"
assert_false "native ipv6 2001:db8:1234::1" is_warp_or_proxy_ip "2001:db8:1234::1"

# 3. Ping parser (iputils decimal loss, BusyBox without mdev, 100% loss, unreachable)
_iputils_out="PING 203.0.113.10 (203.0.113.10) 56(84) bytes of data.
64 bytes from 203.0.113.10: icmp_seq=1 ttl=50 time=186 ms
--- 203.0.113.10 ping statistics ---
6 packets transmitted, 5 received, 16.6667% packet loss, time 5012ms
rtt min/avg/max/mdev = 167.726/185.095/204.362/15.006 ms"
assert_true "parse iputils ok" parse_ping_output "$_iputils_out"
assert_eq "parse iputils rtt" "185" "$RTT_ms"
assert_eq "parse iputils jitter" "15.006" "$RTT_JITTER"
assert_eq "parse iputils loss" "16.6667" "$RTT_LOSS"

_busybox_out="PING 198.51.100.42 (198.51.100.42): 56 data bytes
--- 198.51.100.42 ping statistics ---
3 packets transmitted, 2 packets received, 33% packet loss
round-trip min/avg/max = 199.672/203.879/208.087 ms"
assert_true "parse busybox ok" parse_ping_output "$_busybox_out"
assert_eq "parse busybox rtt" "204" "$RTT_ms"
assert_eq "parse busybox loss" "33" "$RTT_LOSS"

_unreach_out="PING 2001:db8:1234::1: 56 data bytes
From 2001:db8:abcd::1 icmp_seq=1 Destination unreachable: Port unreachable
6 packets transmitted, 0 received, +3 errors, 100% packet loss, time 5101ms"
assert_false "parse unreachable returns false" parse_ping_output "$_unreach_out"
assert_eq "parse unreachable sets error" "unreachable" "$RTT_ERROR"
assert_eq "parse unreachable loss" "100" "$RTT_LOSS"

# 4. udp_mem floor invariant across page sizes (4K / 16K / 64K) and low/medium RAM
for _ps in 4096 16384 65536; do
    _u=$(calc_udp_mem 430964736 8388608 "$_ps" "low" 0)
    _hi=$(printf '%s' "$_u" | awk '{print $3}')
    _ok=$(awk -v hi="$_hi" -v ps="$_ps" -v mb=8388608 'BEGIN { print (hi * ps >= 4 * mb) ? 1 : 0 }')
    assert_eq "udp_mem floor 0.40G 8MB ps=${_ps}" "1" "$_ok"

    _u2=$(calc_udp_mem 998244352 16777216 "$_ps" "medium" 0)
    _hi2=$(printf '%s' "$_u2" | awk '{print $3}')
    _ok2=$(awk -v hi="$_hi2" -v ps="$_ps" -v mb=16777216 'BEGIN { print (hi * ps >= 4 * mb) ? 1 : 0 }')
    assert_eq "udp_mem floor 0.93G 16MB ps=${_ps}" "1" "$_ok2"
done

# 5. Profile, jitter cap, loss-based tcp_retries2 & --max-mb override
TUNETCP_SKIP_PROC_CHECK=1
export TUNETCP_SKIP_PROC_CHECK

MEM_G="1.92"; BW_Mbps="1000"; RTT_ms="171"; MAX_MB_OVERRIDE=""; PROFILE="proxy"
RTT_JITTER="0"; RTT_LOSS="0"
calculate_params
assert_eq "proxy 1.92G 1000M 171ms bucket" "32" "$MAX_MB"
assert_eq "proxy 0% loss retries2" "8" "$TCP_RETRIES2"
assert_eq "proxy syn_retries" "3" "$TCP_SYN_RETRIES"
assert_eq "proxy tw_reuse" "1" "$TCP_TW_REUSE"
assert_eq "proxy notsent_lowat large BDP" "262144" "$TCP_NOTSENT_LOWAT"

RTT_LOSS="3"; calculate_params; assert_eq "proxy 3% loss retries2" "10" "$TCP_RETRIES2"
RTT_LOSS="10"; calculate_params; assert_eq "proxy 10% loss retries2" "12" "$TCP_RETRIES2"
RTT_LOSS="20"; calculate_params; assert_eq "proxy 20% loss retries2" "15" "$TCP_RETRIES2"

# Jitter +20% capped at tier cap (medium cap = 32 MB)
RTT_JITTER="80"; RTT_LOSS="0"; calculate_params
assert_eq "jitter +20% capped at 32MB" "33554432" "$MAX_BYTES"

# Jitter +20% raises non-capped bucket (8MB * 1.2 = 10066329.6 -> 10066330)
RTT_ms="40"; RTT_JITTER="20"; calculate_params
assert_eq "jitter +20% raises 8MB bucket" "10066330" "$MAX_BYTES"

# balanced profile
# shellcheck disable=SC2034
PROFILE="balanced"; RTT_ms="171"; RTT_JITTER="0"; RTT_LOSS="0"; calculate_params
assert_eq "balanced syn_retries" "4" "$TCP_SYN_RETRIES"
assert_eq "balanced tw_reuse" "2" "$TCP_TW_REUSE"
assert_eq "balanced notsent_lowat unset" "" "$TCP_NOTSENT_LOWAT"
assert_eq "balanced 0% loss retries2" "10" "$TCP_RETRIES2"
RTT_LOSS="10"; calculate_params; assert_eq "balanced 10% loss retries2" "15" "$TCP_RETRIES2"

# --max-mb override
# shellcheck disable=SC2034
MAX_MB_OVERRIDE="16"; RTT_ms="9"; BW_Mbps="30"; MEM_G="0.94"; calculate_params
assert_eq "max-mb override 16MB" "16777216" "$MAX_BYTES"

# 6. XPS hex mask generation
assert_eq "xps cpu 0"  "1"          "$(calc_xps_mask 0)"
assert_eq "xps cpu 1"  "2"          "$(calc_xps_mask 1)"
assert_eq "xps cpu 7"  "80"         "$(calc_xps_mask 7)"
assert_eq "xps cpu 8"  "100"        "$(calc_xps_mask 8)"
assert_eq "xps cpu 32" "1,00000000" "$(calc_xps_mask 32)"

# 7. Rendered config must exclude dangerous/deprecated keys
_cfg=$(render_sysctl_config)
assert_false "no tcp_abort_on_overflow" sh -c "printf '%s' \"\$1\" | grep -q 'tcp_abort_on_overflow'" _ "$_cfg"
assert_false "no tcp_thin_dupack"       sh -c "printf '%s' \"\$1\" | grep -q 'tcp_thin_dupack'" _ "$_cfg"
assert_false "no tcp_fastopen_connect"  sh -c "printf '%s' \"\$1\" | grep -q 'tcp_fastopen_connect'" _ "$_cfg"
assert_false "no rp_filter"             sh -c "printf '%s' \"\$1\" | grep -q 'rp_filter'" _ "$_cfg"
assert_false "no accept_ra"             sh -c "printf '%s' \"\$1\" | grep -q 'accept_ra'" _ "$_cfg"
assert_true  "has tcp_ecn = 2"          sh -c "printf '%s' \"\$1\" | grep -q '^net.ipv4.tcp_ecn = 2$'" _ "$_cfg"
assert_true  "has tcp_fastopen = 3"     sh -c "printf '%s' \"\$1\" | grep -q '^net.ipv4.tcp_fastopen = 3$'" _ "$_cfg"
assert_true  "has port range 10000"     sh -c "printf '%s' \"\$1\" | grep -q '^net.ipv4.ip_local_port_range = 10000 65535$'" _ "$_cfg"

# 8. CLI error handling & dry-run execution
assert_false "cli missing -b arg fails" env TUNETCP_SOURCE_ONLY=0 sh "$TUNETCP" -b
assert_false "cli invalid -m abc fails" env TUNETCP_SOURCE_ONLY=0 sh "$TUNETCP" --dry-run -m abc -r 50 -y
assert_false "cli invalid profile fails" env TUNETCP_SOURCE_ONLY=0 sh "$TUNETCP" --dry-run -m 1 -r 50 -p invalid -y

_dr_out=$(TUNETCP_SOURCE_ONLY=0 sh "$TUNETCP" --dry-run -m 1.92 -b 1000 -r 171 -p proxy -y 2>&1)
assert_true "dry-run exits with planned config" sh -c "printf '%s' \"\$1\" | grep -q 'Auto-generated by TuneTCP v3.0.0'" _ "$_dr_out"
assert_true "dry-run declares read-only"        sh -c "printf '%s' \"\$1\" | grep -q 'NO files, modules, sysctls, or qdiscs were modified'" _ "$_dr_out"

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
