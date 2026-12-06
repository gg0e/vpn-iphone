#!/usr/bin/env bash
# Personal VPN server installer: Xray (VLESS + Reality) + Hysteria2.
# Works next to an existing website: if TCP 443 is taken, Reality uses 8443.
# Usage (as root):  bash install.sh
# Optional env:     SNI=www.microsoft.com  PORT=8443  HY_PORT=443  NAME=MyVPN
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "شغّل السكربت كـ root (sudo -i)"; exit 1; }

SNI="${SNI:-www.microsoft.com}"
NAME="${NAME:-MyVPN}"

port_used() { ss -H -l"$1"n "sport = :$2" 2>/dev/null | grep -q .; }

if [ -z "${PORT:-}" ]; then
  if port_used t 443; then PORT=8443; else PORT=443; fi
fi
if [ -z "${HY_PORT:-}" ]; then
  if port_used u 443; then HY_PORT=8443; else HY_PORT=443; fi
fi

echo "==> تنصيب الحزم"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl openssl qrencode ca-certificates

echo "==> تفعيل BBR لتسريع الاتصال"
cat >/etc/sysctl.d/99-vpn-bbr.conf <<EOF
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
sysctl --system >/dev/null || true

echo "==> تنصيب Xray"
bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

UUID="$(xray uuid)"
KEYS="$(xray x25519)"
# Line 1 = private key, line 2 = public key ("Public key" or "Password" in newer versions)
PRIV="$(echo "$KEYS" | sed -n 1p | awk -F': *' '{print $2}')"
PUB="$(echo "$KEYS" | sed -n 2p | awk -F': *' '{print $2}')"
SID="$(openssl rand -hex 8)"

cat >/usr/local/etc/xray/config.json <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "listen": "0.0.0.0",
    "port": $PORT,
    "protocol": "vless",
    "settings": {
      "clients": [{ "id": "$UUID", "flow": "xtls-rprx-vision" }],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "dest": "$SNI:443",
        "serverNames": ["$SNI"],
        "privateKey": "$PRIV",
        "shortIds": ["$SID"]
      }
    },
    "sniffing": { "enabled": true, "destOverride": ["http", "tls", "quic"] }
  }],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "rules": [{ "type": "field", "ip": ["geoip:private"], "outboundTag": "block" }]
  }
}
EOF
systemctl enable xray >/dev/null 2>&1
systemctl restart xray

echo "==> تنصيب Hysteria2"
bash <(curl -fsSL https://get.hy2.sh/)
HY_PASS="$(openssl rand -hex 16)"
mkdir -p /etc/hysteria
openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout /etc/hysteria/key.pem -out /etc/hysteria/cert.pem \
  -subj "/CN=bing.com" -days 3650 2>/dev/null
PIN="$(openssl x509 -noout -fingerprint -sha256 -in /etc/hysteria/cert.pem | cut -d= -f2)"
cat >/etc/hysteria/config.yaml <<EOF
listen: :$HY_PORT
tls:
  cert: /etc/hysteria/cert.pem
  key: /etc/hysteria/key.pem
auth:
  type: password
  password: $HY_PASS
masquerade:
  type: proxy
  proxy:
    url: https://www.bing.com
    rewriteHost: true
EOF
id hysteria >/dev/null 2>&1 && chown -R hysteria /etc/hysteria
systemctl enable hysteria-server >/dev/null 2>&1
systemctl restart hysteria-server

echo "==> فتح المنافذ بالجدار الناري"
if command -v ufw >/dev/null && ufw status | grep -q active; then
  ufw allow "$PORT"/tcp
  ufw allow "$HY_PORT"/udp
fi

IP="$(curl -4 -fsS https://api.ipify.org || hostname -I | awk '{print $1}')"

VLESS="vless://$UUID@$IP:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp#$NAME-Reality"
HY2="hysteria2://$HY_PASS@$IP:$HY_PORT/?sni=bing.com&insecure=1&pinSHA256=$PIN#$NAME-Hysteria2"

printf '%s\n%s\n' "$VLESS" "$HY2" >/root/vpn-links.txt
chmod 600 /root/vpn-links.txt

echo
echo "================ جاهز ✅ ================"
echo "رابط 1 (VLESS Reality - الأساسي):"
echo "$VLESS"
qrencode -t ansiutf8 "$VLESS"
echo
echo "رابط 2 (Hysteria2 - احتياط وسريع):"
echo "$HY2"
qrencode -t ansiutf8 "$HY2"
echo
echo "الروابط محفوظة بـ /root/vpn-links.txt"
echo "انتبه: إذا شركة السيرفر عدها جدار ناري بلوحة التحكم، افتح $PORT/tcp و $HY_PORT/udp"
systemctl --no-pager --quiet is-active xray && echo "Xray: شغال" || echo "Xray: ما اشتغل! شوف: journalctl -u xray"
systemctl --no-pager --quiet is-active hysteria-server && echo "Hysteria2: شغال" || echo "Hysteria2: ما اشتغل! شوف: journalctl -u hysteria-server"
