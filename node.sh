#!/usr/bin/env bash
set -euo pipefail
umask 077
base=/opt/xray-node
live=/etc/letsencrypt/live/xray-node
render() {
  local ip=$1 id=$2 token=$3
  mkdir -p web
  echo "vless://$id@$ip:443?encryption=none&security=tls&type=tcp#$ip" > link
  echo "https://$ip:8443/$token" > sub
  base64 < link | tr -d '\n' > "web/$token"
  cat > config.json <<JSON
{"inbounds":[{"listen":"0.0.0.0","port":443,"protocol":"vless",
"settings":{"clients":[{"id":"$id"}],"decryption":"none"},
"streamSettings":{"network":"tcp","security":"tls","tlsSettings":{
"minVersion":"1.2","certificates":[{"certificateFile":"$base/fullchain.pem","keyFile":"$base/privkey.pem"}]}}}],
"outbounds":[{"protocol":"freedom"}]}
JSON
}
merge() (
  local token tmp
  token=$(basename "$(cat sub)")
  tmp=$(mktemp .merge.XXXXXX)
  trap 'rm -f "$tmp" "$tmp.out"' EXIT
  { cat link; cat; } | awk '!seen[$0]++' > "$tmp"
  grep -Evq '^vless://[a-f0-9-]{36}@[0-9.]+:443\?encryption=none&security=tls&type=tcp#[0-9.]+$' "$tmp" && exit 1
  base64 < "$tmp" | tr -d '\n' > "$tmp.out"
  chmod 644 "$tmp.out"
  mv "$tmp.out" "web/$token"
  cat sub
)
valid_ipv4() {
  python3 - "$1" <<'PY'
import ipaddress, sys
try:
    ip = ipaddress.IPv4Address(sys.argv[1])
except ValueError:
    sys.exit(1)
sys.exit(0 if ip.is_global and not ip.is_multicast and not ip.is_reserved else 1)
PY
}
route_ipv4() {
  python3 - <<'PY'
import socket
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
    sock.connect(("1.1.1.1", 443))
    print(sock.getsockname()[0])
PY
}
install_options() {
  ip=${1:-}
  local email=${2:-} url
  if [[ $ip == *@* && $# == 1 ]]; then
    email=$ip
    ip=
  fi
  if [[ -z $ip ]]; then
    ip=$(route_ipv4 2>/dev/null) || ip=
    if ! valid_ipv4 "$ip"; then
      for url in https://api.ipify.org https://checkip.amazonaws.com; do
        ip=$(curl -q -4fsS --noproxy '*' --max-time 8 "$url") || { ip=; continue; }
        valid_ipv4 "$ip" && break
      done
    fi
  fi
  valid_ipv4 "$ip" || { echo '无法确定公网 IPv4，请指定 install 公网IPv4' >&2; return 1; }
  contact=(--register-unsafely-without-email)
  if [[ -n $email ]]; then
    contact=(-m "$email")
  fi
}
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0
case ${1:-} in
 clash|singbox) echo "$(cat "$base/sub")/$1"; exit ;;
 link|sub) cat "$base/$1"; exit ;;
 merge) cd "$base"; merge; exit ;;
 renew)
  cd "$base"
  venv/bin/certbot renew --cert-name xray-node -q
  if ! cmp -s "$live/fullchain.pem" fullchain.pem || ! cmp -s "$live/privkey.pem" privkey.pem || [[ -f pending ]]; then
    touch pending
    for file in fullchain.pem privkey.pem; do
      install -m 640 -g xraynode "$live/$file" "$file.new"
      mv "$file.new" "$file"
    done
    ./xray run -test -c config.json
    systemctl restart xray-node xray-sub
    rm pending
  fi
  exit ;;
 install) ;;
 *) echo 'Usage: node.sh install [IPv4] [email] | link | sub | clash | singbox | merge'; exit 2 ;;
esac
[[ $EUID == 0 && ! -e $base ]] || { echo 'Requires root and unused /opt/xray-node'; exit 1; }
shift
[[ $# -le 2 ]] || exit 2
install_options "$@"
echo "公网 IPv4: $ip"
python3 - <<'PY'
import socket
for port in (80,443,8443):
    with socket.socket() as s: s.bind(("",port))
PY
case $(uname -m) in
 x86_64) arch=64; sum=b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82 ;;
 aarch64) arch=arm64-v8a; sum=64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be ;;
 *) exit 2 ;;
esac
umask 022
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y python3-venv curl unzip ca-certificates openssl
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fLsS --proto '=https' "https://github.com/XTLS/Xray-core/releases/download/v26.11.9/Xray-linux-$arch.zip" -o "$work/core.zip"
echo "$sum  $work/core.zip" | sha256sum -c -
mkdir -m 700 "$base"
trap 'rm -rf "$work"; rm -rf "$base/venv"; rmdir "$base"' EXIT
python3 -m venv "$base/venv"
"$base/venv/bin/pip" install 'certbot>=5.4,<6'
"$base/venv/bin/certbot" certonly --standalone --preferred-profile shortlived --ip-address "$ip" --cert-name xray-node --agree-tos "${contact[@]}" -n
trap 'rm -rf "$work"' EXIT
useradd --system --user-group --no-create-home --shell /usr/sbin/nologin xraynode
install -d -m 750 -g xraynode "$base"
install -m 700 "$0" /usr/local/bin/xray-node
cd "$base"

unzip -p "$work/core.zip" xray > xray
chmod 755 xray
render "$ip" "$(cat /proc/sys/kernel/random/uuid)" "$(openssl rand -hex 32)"
chgrp xraynode config.json web
chmod 640 config.json
chmod 750 web
chmod 644 web/*
cat > serve.py <<'PY'
import http.server, ssl, pathlib, base64, json, urllib.parse

def subscription(fmt):
    data = file.read_bytes()
    if not fmt:
        return data
    proxies = []
    for line in base64.b64decode(data).decode().splitlines():
        u = urllib.parse.urlsplit(line)
        name = u.hostname
        if fmt == '/clash':
            proxies.append(dict(name=name, type='vless', server=name, port=u.port,
                                uuid=u.username, tls=True, network='tcp', udp=True,
                                servername=name, **{'skip-cert-verify':False}))
        else:
            proxies.append(dict(tag=name, type='vless', server=name, server_port=u.port,
                                uuid=u.username, tls=dict(enabled=True, server_name=name)))
    if fmt == '/clash':
        config = {'mixed-port':7890,'allow-lan':False,'mode':'rule','proxies':proxies,
                  'proxy-groups':[dict(name='Nodes',type='select',proxies=[p['name'] for p in proxies])],
                  'rules':['MATCH,Nodes']}
    else:
        config = dict(inbounds=[dict(type='mixed',listen='127.0.0.1',listen_port=7890)],
                      outbounds=[dict(type='selector',tag='nodes',outbounds=[p['tag'] for p in proxies])] + proxies,
                      route=dict(final='nodes'))
    return json.dumps(config,indent=2).encode()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        if self.path not in (path, path+'/clash', path+'/singbox'):
            return self.send_error(404)
        data=subscription(self.path[len(path):])
        self.send_response(200)
        self.send_header("Cache-Control","no-store")
        self.send_header("Content-Type","text/plain")
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        self.wfile.write(data)
file,=pathlib.Path('web').iterdir()
path='/'+file.name
ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain('fullchain.pem','privkey.pem')
class Server(http.server.ThreadingHTTPServer):
    def finish_request(self,sock,addr):
        sock.settimeout(10)
        with ctx.wrap_socket(sock,server_side=True) as tls:
            super().finish_request(tls,addr)
Server(('0.0.0.0',8443),Handler).serve_forever()
PY
chmod 644 serve.py
umask 022
for unit in xray-node xray-sub; do
  command="$base/xray run -c config.json"
  [[ $unit == xray-sub ]] && command="/usr/bin/python3 $base/serve.py"
  cat > "/etc/systemd/system/$unit.service" <<UNIT
[Unit]
After=network.target
[Service]
User=xraynode
WorkingDirectory=$base
ExecStart=$command
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
Restart=on-failure
[Install]
WantedBy=multi-user.target
UNIT
done
cat > /etc/systemd/system/xray-renew.service <<UNIT
[Service]
Type=oneshot
ExecStart=/usr/local/bin/xray-node renew
UNIT
cat > /etc/systemd/system/xray-renew.timer <<UNIT
[Timer]
OnBootSec=5min
OnUnitActiveSec=6h
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable xray-node xray-sub
systemctl enable --now xray-renew.timer
xray-node renew
cat sub
