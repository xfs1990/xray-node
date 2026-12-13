#!/usr/bin/env bash
set -euo pipefail
umask 077
base=/opt/xray-node
live=/etc/letsencrypt/live/xray-node
validate_port() {
  [[ $1 =~ ^[1-9][0-9]{0,4}$ && $1 -le 65535 && $1 != 80 && $1 != 8443 ]] ||
    { echo 'VLESS 端口须为 1–65535，不能使用 80 或 8443' >&2; return 1; }
}
select_vless_port() {
  if [[ -n ${1:-} ]]; then
    validate_port "$1" || return 1
  fi
  python3 - "${1:-}" <<'PY'
import random, socket, sys
requested = sys.argv[1]
ports = [int(requested)] if requested else list(range(49152, 65536))
random.SystemRandom().shuffle(ports)
for port in ports:
    with socket.socket() as sock:
        try:
            sock.bind(('', port))
        except OSError as error:
            if requested:
                sys.exit(f"指定的 TCP 端口 {port} 不可用，{error}")
            continue
        print(port)
        break
else:
    sys.exit("找不到空闲的高位 TCP 端口")
PY
}
change_port() {
  validate_port "$1"
  python3 - "$1" <<'PY'
import base64, json, os, socket, subprocess, sys, tempfile, time
from pathlib import Path
port = int(sys.argv[1])
config, link = Path('config.json'), Path('link')
feed = Path('web') / Path(Path('sub').read_text().strip()).name
cfg = json.loads(config.read_bytes())
inbound = cfg['inbounds'][0]
old = inbound['port']
if old == port:
    print('VLESS TCP', port)
    sys.exit()
with socket.socket() as sock:
    sock.bind(('',port))
inbound['port'] = port
before = link.read_bytes().strip()
after = before.replace(f':{old}?'.encode(), f':{port}?'.encode(), 1)
lines = base64.b64decode(feed.read_bytes(),validate=True).splitlines()
if before == after or before not in lines:
    sys.exit('节点与订阅不一致，已取消')
lines[lines.index(before)] = after
changes = {config:json.dumps(cfg).encode(), link:after+b'\n',
           feed:base64.b64encode(b'\n'.join(lines)+b'\n')}
def restart():
    subprocess.run(['systemctl','restart','xray-node'],check=True)
with tempfile.TemporaryDirectory(dir='.') as tmp:
    for dest,data in changes.items():
        staged = Path(tmp)/dest.name
        staged.write_bytes(data)
        stat = dest.stat()
        os.chown(staged,stat.st_uid,stat.st_gid)
        staged.chmod(stat.st_mode & 0o777)
        os.link(dest,Path(tmp)/(dest.name+'.old'))
    subprocess.run(['./xray','run','-test','-c',str(Path(tmp)/config.name)],check=True)
    try:
        os.replace(Path(tmp)/config.name,config)
        restart()
        for _ in range(50):
            try:
                with socket.create_connection(('127.0.0.1',port),timeout=.3):
                    break
            except OSError:
                time.sleep(.1)
        else:
            raise RuntimeError('新端口未监听')
        for dest in (link,feed):
            os.replace(Path(tmp)/dest.name,dest)
    except BaseException:
        for dest in changes:
            backup = Path(tmp)/(dest.name+'.old')
            if not backup.samefile(dest):
                os.replace(backup,dest)
        restart()
        raise
print('VLESS TCP', port, '请刷新订阅')
PY
}
render() {
  local ip=$1 id=$2 token=$3 port=${4:?missing VLESS port}
  mkdir -p web
  echo "vless://$id@$ip:$port?encryption=none&security=tls&type=tcp#$ip" > link
  echo "https://$ip:8443/$token" > sub
  base64 < link | tr -d '\n' > "web/$token"
  cat > config.json <<JSON
{"inbounds":[{"listen":"0.0.0.0","port":$port,"protocol":"vless",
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
  grep -Evq '^vless://[a-f0-9-]{36}@[0-9.]+:[1-9][0-9]{0,4}\?encryption=none&security=tls&type=tcp#[0-9.]+$' "$tmp" && exit 1
  python3 - "$tmp" <<'PY'
import sys, urllib.parse
for line in open(sys.argv[1]):
    if not urllib.parse.urlsplit(line).port:
        sys.exit(1)
PY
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
 port) cd "$base"; change_port "${2:?用法 xray-node port 23456}"; exit ;;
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
 *) echo 'Usage: node.sh install [--port N] [IPv4] [email] | link | sub | clash | singbox | merge'; exit 2 ;;
esac
[[ $EUID == 0 && ! -e $base ]] || { echo 'Requires root and unused /opt/xray-node'; exit 1; }
shift
requested_port=
if [[ ${1:-} == --port ]]; then
  requested_port=${2:?缺少端口号}
  shift 2
fi
[[ $# -le 2 ]] || exit 2
port=$(select_vless_port "$requested_port")
install_options "$@"
echo "公网 IPv4: $ip"
python3 - <<'PY'
import socket
for port in (80,8443):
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
render "$ip" "$(cat /proc/sys/kernel/random/uuid)" "$(openssl rand -hex 32)" "$port"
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
echo "VLESS TCP $port，请在防火墙和安全组放行 TCP 80、8443、$port"
cat sub
