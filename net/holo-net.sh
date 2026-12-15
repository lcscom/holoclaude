#!/usr/bin/env bash
# Holodeck 포트그룹(VDS-ESX10-HoloPG 등)에 붙인 Ubuntu 24.04 VM의 IP 설정 (netplan)
#
# 1-NIC (Holodeck NIC로 전부, 기본값):
#   sudo ./net/holo-net.sh
#   sudo ./net/holo-net.sh --ip 10.1.10.141/25
# 2-NIC (인터넷은 관리망 NIC, Holodeck NIC는 10.1.0.0/20만):
#   sudo ./net/holo-net.sh --mgmt-if ens34 --mgmt-ip 192.168.111.180/24 --mgmt-gw 192.168.111.1 --mgmt-dns 192.168.111.1
# 미리보기만:  ./net/holo-net.sh --dry-run
set -euo pipefail

IP=10.1.10.140/25; GW=10.1.10.129; DNS=10.1.10.129; SEARCH="site-a.vcf.lab, vcf.lab"
HOLO_ROUTES=10.1.0.0/20; IF=""; MGMT_IF=""; MGMT_IP=""; MGMT_GW=""; MGMT_DNS=""; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --if) IF=$2; shift;; --ip) IP=$2; shift;; --gw) GW=$2; shift;; --dns) DNS=$2; shift;;
    --routes) HOLO_ROUTES=$2; shift;;
    --mgmt-if) MGMT_IF=$2; shift;; --mgmt-ip) MGMT_IP=$2; shift;; --mgmt-gw) MGMT_GW=$2; shift;; --mgmt-dns) MGMT_DNS=$2; shift;;
    --dry-run) DRY=1;; -h|--help) sed -n '2,10p' "$0"; exit 0;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 1;;
  esac; shift
done

NICS=$(ls /sys/class/net 2>/dev/null | grep -Ev '^(lo|docker|veth|br-|virbr|wl)' || true)
[ -z "$IF" ] && IF=$(echo "$NICS" | grep -v "^${MGMT_IF:-__none__}$" | head -1)
[ -n "$IF" ] || { echo "NIC를 찾지 못했습니다. --if 로 지정하세요. (현재: $NICS)" >&2; exit 1; }
case "$IP" in */*) ;; *) IP="$IP/25";; esac
echo "Holodeck NIC: $IF  IP: $IP  GW: $GW  DNS: $DNS${MGMT_IF:+   | 관리망 NIC: $MGMT_IF $MGMT_IP gw $MGMT_GW}"

# ---------------------------------------------------------------- YAML
DNS_LIST="$DNS${MGMT_DNS:+, $MGMT_DNS}"
if [ -z "$MGMT_IF" ]; then
  HOLO_ROUTE_YAML="        - to: default
          via: $GW"
else
  HOLO_ROUTE_YAML=""
  for r in ${HOLO_ROUTES//,/ }; do HOLO_ROUTE_YAML+="        - to: $r
          via: $GW
"; done
  HOLO_ROUTE_YAML="${HOLO_ROUTE_YAML%$'\n'}"
fi
YAML="network:
  version: 2
  renderer: NetworkManager
  ethernets:
    $IF:
      dhcp4: false
      dhcp6: false
      addresses: [$IP]
      routes:
$HOLO_ROUTE_YAML
      nameservers:
        addresses: [$DNS_LIST]
        search: [$SEARCH]"
if [ -n "$MGMT_IF" ]; then
  [ -n "$MGMT_IP" ] && [ -n "$MGMT_GW" ] || { echo "--mgmt-ip, --mgmt-gw 가 필요합니다." >&2; exit 1; }
  YAML+="
    $MGMT_IF:
      dhcp4: false
      dhcp6: false
      addresses: [$MGMT_IP]
      routes:
        - to: default
          via: $MGMT_GW"
fi

if [ $DRY -eq 1 ]; then echo "----- /etc/netplan/50-holodeck.yaml"; echo "$YAML"; exit 0; fi
[ "$(id -u)" -eq 0 ] || { echo "sudo 로 실행하세요: sudo $0 $*" >&2; exit 1; }

# ---------------------------------------------------------------- apply
BK=/etc/netplan/backup-$(date +%Y%m%d-%H%M%S)
mkdir -p "$BK"
for f in /etc/netplan/*.yaml; do
  [ -e "$f" ] || continue
  [ "$f" = /etc/netplan/50-holodeck.yaml ] && { cp -a "$f" "$BK/"; continue; }
  # 같은 NIC를 DHCP 등으로 잡는 기존 파일은 백업 후 비활성화
  if grep -qE "^\s+($IF|${MGMT_IF:-__none__}):" "$f"; then mv "$f" "$BK/"; echo "비활성화(백업): $f → $BK/"; fi
done
# cloud-init이 재부팅 때 네트워크를 다시 덮어쓰지 않게
if [ -d /etc/cloud/cloud.cfg.d ]; then echo "network: {config: disabled}" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg; fi

echo "$YAML" > /etc/netplan/50-holodeck.yaml
chmod 600 /etc/netplan/*.yaml
netplan generate
# NetworkManager의 기존 자동 연결(Wired connection 등)이 같은 NIC를 잡지 않도록 정리
if command -v nmcli >/dev/null; then
  nmcli -t -f NAME,DEVICE,FILENAME con show 2>/dev/null | while IFS=: read -r name dev file; do
    case "$file" in *netplan*) continue;; esac
    if [ "$dev" = "$IF" ] || { [ -n "$MGMT_IF" ] && [ "$dev" = "$MGMT_IF" ]; }; then
      nmcli con delete "$name" >/dev/null 2>&1 && echo "NM 연결 삭제: $name"
    fi
  done
fi
netplan apply
sleep 3

# ---------------------------------------------------------------- verify
ok(){ printf "  %-34s %s\n" "$1" "$2"; }
echo; echo "== 확인"
ok "주소" "$(ip -br addr show "$IF" | awk '{print $3}')"
ok "기본 경로" "$(ip route show default | head -1)"
ok "holorouter $GW" "$(ping -c1 -W2 "$GW" >/dev/null 2>&1 && echo OK || echo 실패)"
ok "ntp/gw 10.1.1.1" "$(ping -c1 -W2 10.1.1.1 >/dev/null 2>&1 && echo OK || echo 실패)"
ok "DNS alb-a.site-a.vcf.lab" "$(getent hosts alb-a.site-a.vcf.lab | awk '{print $1}' || true)"
HTTP(){ if command -v curl >/dev/null; then curl -sk -o /dev/null -m 8 -w '%{http_code}' "$1" || echo 실패
        else wget -q --spider --no-check-certificate -T 8 "$1" >/dev/null 2>&1 && echo OK || echo 실패; fi; }
ok "Avi https://alb-a" "$(HTTP https://alb-a.site-a.vcf.lab)"
NET=$(HTTP https://claude.ai)
ok "인터넷 https://claude.ai" "$NET"
ok "DNS(외부) github.com" "$(getent hosts github.com | awk '{print $1}' | head -1 || true)"
echo
case "$NET" in
  실패|000)
    echo "※ 외부 인터넷이 안 됩니다. 다음 중 하나:"
    echo "   1) holorouter에서 Holodeck 대역 외부 트래픽에 NAT(MASQUERADE) 설정"
    echo "   2) 관리망 vNIC를 추가하고 2-NIC 모드로 다시 실행:"
    echo "      sudo $0 --ip $IP --mgmt-if <NIC> --mgmt-ip <IP/prefix> --mgmt-gw <GW> --mgmt-dns <DNS>"
    echo "   원복: sudo cp $BK/*.yaml /etc/netplan/ && sudo rm /etc/netplan/50-holodeck.yaml && sudo netplan apply";;
  *) echo "다음 단계: wget -qO- https://raw.githubusercontent.com/lcscom/holoclaude/main/install.sh | bash";;
esac
