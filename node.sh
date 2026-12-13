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
join_code() {
  "$base/venv/bin/python" - "$base" "$@" <<'PY'
import base64, os, secrets, sys, tempfile, time
from pathlib import Path
from cryptography.hazmat.primitives import hashes, serialization as ser
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.exceptions import InvalidTag

root = Path(sys.argv[1])
keyfile = root/'join.key'
mode = sys.argv[2]
label = b'xnode://v1/'
def encode(data):
    return base64.urlsafe_b64encode(data).decode().rstrip('=')
def decode(text):
    if not 0 < len(text) <= 512:
        raise ValueError
    data = base64.urlsafe_b64decode(text+'='*(-len(text)%4))
    if encode(data) != text:
        raise ValueError
    return data
def public(key):
    return key.public_key().public_bytes(ser.Encoding.Raw,ser.PublicFormat.Raw)
def cipher(key,peer,sender,recipient):
    shared = key.exchange(X25519PublicKey.from_public_bytes(peer))
    return AESGCM(HKDF(algorithm=hashes.SHA256(),length=32,salt=None,
                       info=label+sender+recipient).derive(shared))
if mode == 'join':
    if not keyfile.exists():
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            staged = Path(tmp)/'private'
            staged.write_bytes(secrets.token_bytes(32))
            staged.chmod(0o600)
            try:
                os.link(staged,keyfile)
            except FileExistsError:
                pass
    print('xray-node pack '+encode(public(X25519PrivateKey.from_private_bytes(keyfile.read_bytes()))))
    sys.exit()
try:
    arg = sys.argv[3]
    if mode == 'pack':
        recipient = decode(arg)
        key = X25519PrivateKey.generate()
        sender = public(key)
        nonce = secrets.token_bytes(12)
        data = int(time.time()).to_bytes(8,'big')+(root/'link').read_bytes().strip()
        encrypted = cipher(key,recipient,sender,recipient).encrypt(nonce,data,label)
        print(label.decode()+encode(sender+nonce+encrypted))
    elif mode == 'open':
        if not arg.startswith(label.decode()) or not keyfile.exists():
            raise ValueError
        raw = decode(arg[len(label):])
        key = X25519PrivateKey.from_private_bytes(keyfile.read_bytes())
        plain = cipher(key,raw[:32],raw[:32],public(key)).decrypt(raw[32:44],raw[44:],label)
        if not -300 <= time.time()-int.from_bytes(plain[:8],'big') <= 3600:
            sys.exit('加入码过期或时钟有偏差，请重新生成')
        print(plain[8:].decode('ascii'))
except (IndexError,ValueError,InvalidTag):
    sys.exit('加入码或公钥无效，请使用对应节点生成的完整内容')
PY
}
add_node() {
  local incoming
  if [[ $# == 1 ]]; then
    incoming=$1
  elif [[ -t 0 ]]; then
    read -rsp '粘贴其他节点的通用 HTTPS 订阅地址或 xnode:// 加入码并回车（隐藏输入） ' incoming || return 1
    echo
  else
    IFS= read -r incoming || [[ -n $incoming ]] || return 1
  fi
  if [[ $incoming == xnode://* ]]; then
    incoming=$(join_code open "$incoming") || return 1
  fi
  printf '%s\n' "$incoming" | python3 -c '
import base64, fcntl, ipaddress, os, re, sys, tempfile, uuid
from pathlib import Path

def parse(line):
    match = re.fullmatch(r"vless://([a-f0-9-]{36})@([0-9.]+):([1-9][0-9]{0,4})\?encryption=none&security=tls&type=tcp#\2", line)
    try:
        if match and int(match[3]) <= 65535 and str(uuid.UUID(match[1])) == match[1]:
            return str(ipaddress.IPv4Address(match[2]))
    except ValueError:
        pass
    sys.exit("无效节点，请使用 xray-node link 输出的单节点链接")

def fetch_node(url):
    import http.client, ssl
    match = re.fullmatch(r"https://([0-9.]+):8443/([a-f0-9]{64})/?",url)
    if not match:
        sys.exit("请复制完整的通用订阅地址，不带 /clash 或 /singbox")
    try:
        host = ipaddress.IPv4Address(match[1])
        if not host.is_global or host.is_multicast or host.is_reserved:
            sys.exit("仅支持公网 IPv4")
        if str(host) == parse(Path("link").read_text().strip()):
            sys.exit("请使用其他节点的订阅地址")
        conn = http.client.HTTPSConnection(str(host),8443,timeout=12,context=ssl.create_default_context())
        try:
            conn.request("GET","/"+match[2])
            response = conn.getresponse()
            if response.status != 200:
                sys.exit(f"读取订阅失败，HTTP {response.status}")
            body = response.read(65537)
        finally:
            conn.close()
        if len(body)>65536:
            sys.exit("订阅过大")
        entries = base64.b64decode(body.strip(),validate=True).decode("ascii").splitlines()
        if not entries or parse(entries[0]) != str(host):
            sys.exit("订阅首节点和地址不匹配")
        return entries[0]
    except ssl.SSLError:
        sys.exit("TLS 校验失败，请检查来源节点的 IP 证书")
    except (OSError,http.client.HTTPException,ValueError):
        sys.exit("订阅不可达或格式无效，请检查地址、8443 端口和通用订阅内容")

line = sys.stdin.read().strip()
if line.startswith("https://"):
    line = fetch_node(line)
ip = parse(line)
with open(".join.lock","a") as lock:
    fcntl.flock(lock,fcntl.LOCK_EX)
    local = Path("link").read_text().strip()
    if ip == parse(local):
        sys.exit("不能覆盖本机节点")
    feed = Path("web") / Path(Path("sub").read_text().strip()).name
    lines = base64.b64decode(feed.read_bytes(),validate=True).decode().splitlines()
    nodes = {parse(entry):entry for entry in lines}
    if not lines or lines[0] != local or len(nodes) != len(lines):
        sys.exit("已有订阅不一致，未修改")
    action = "更新" if ip in nodes else "加入"
    nodes[ip] = line
    body = base64.b64encode(("\n".join(nodes.values())+"\n").encode())
    with tempfile.TemporaryDirectory(dir=".") as tmp:
        staged = Path(tmp)/"subscription"
        staged.write_bytes(body)
        staged.chmod(0o644)
        os.replace(staged,feed)
    print(f"已{action} {ip}，共 {len(nodes)} 个节点，请刷新订阅")
'
}
merge() (
  local token tmp
  token=$(basename "$(cat sub)")
  tmp=$(mktemp .merge.XXXXXX)
  trap 'rm -f "$tmp" "$tmp.out"' EXIT
  { cat link; cat; } | awk '!seen[$0]++' > "$tmp"
  grep -Evq '^vless://[a-f0-9-]{36}@[0-9.]+:[1-9][0-9]{0,4}\?encryption=none&security=tls&type=tcp#[0-9.]+$' "$tmp" && exit 1
  python3 - "$tmp" <<'PY'
import sys, urllib.parse, ipaddress, uuid
seen = set()
for line in open(sys.argv[1]):
    u = urllib.parse.urlsplit(line.strip())
    if not u.port or u.hostname in seen or u.hostname != u.fragment:
        sys.exit("节点地址重复或无效，请检查后重新合并")
    ipaddress.IPv4Address(u.hostname)
    uuid.UUID(u.username)
    seen.add(u.hostname)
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
address() {
  case "$1" in
    sub|link) cat "$base/$1" ;;
    clash|singbox) echo "$(cat "$base/sub")/$1" ;;
    *) echo '可选 clash、singbox、sub、link' >&2; return 2 ;;
  esac
}
info() {
  printf '通用订阅  %s\nClash     %s\nsing-box  %s\n' "$(address sub)" "$(address clash)" "$(address singbox)"
}
qr() {
  local value
  value=$(address "${1:-clash}") || return
  printf '%s' "$value" | qrencode -t ANSIUTF8 -o -
}
show_node() {
  local url
  url=$(address sub)
  echo '以下链接和二维码含访问凭据，请勿公开或转发截图。'
  printf '\n本机 VLESS 单节点\n%s\n\n' "$(address link)"
  info
  printf '\n本机 Clash 订阅二维码（仅订阅 A 的用户无需扫描）\n'
  qr clash || echo '二维码生成失败，可用 xray-node qr 重试。' >&2
  printf '\n再次查看请运行 xray-node info\n'
  echo '加入其他节点的订阅：复制最后一行到 A 执行，然后刷新 A 的订阅。'
  echo '命令含密钥，可能留在历史中。也可在 A 运行 xray-node add 后粘贴通用订阅地址。'
  printf "xray-node add '%s'\n" "$url"
}
node_status() {
  local unit
  for unit in xray-node.service xray-sub.service xray-renew.timer; do
    printf '%s  ' "$unit"
    systemctl is-active "$unit" || true
  done
  python3 - <<'PY'
import base64, json, ssl, subprocess, time
from pathlib import Path
port = json.loads(Path('config.json').read_text())['inbounds'][0]['port']
feed = Path('web') / Path(Path('sub').read_text().strip()).name
print('VLESS TCP',port,'  订阅节点数',len(base64.b64decode(feed.read_bytes()).splitlines()))
expiry = subprocess.check_output(['openssl','x509','-in','fullchain.pem','-noout','-enddate'],text=True).strip().split('=',1)[1]
seconds = int(ssl.cert_time_to_seconds(expiry)-time.time())
print('证书到期',expiry)
if seconds <= 0:
    raise SystemExit('证书已过期')
print(f'剩余 {seconds//86400} 天 {seconds//3600%24} 小时 {seconds//60%60} 分钟')
PY
}
reset_credentials() {
  python3 - <<'PY'
import base64, json, os, secrets, sys, subprocess, tempfile, time, uuid
from pathlib import Path
cfg, link, sub = map(Path, ('config.json','link','sub'))
old_url = sub.read_text().strip()
feed = Path('web') / old_url.rsplit('/',1)[1]
newfeed = feed.with_name(secrets.token_hex(32))
data = json.loads(cfg.read_bytes())
client = data['inbounds'][0]['settings']['clients'][0]
old = link.read_text().strip()
uid = str(uuid.uuid4())
new = old.replace('vless://'+client['id']+'@','vless://'+uid+'@',1)
lines = base64.b64decode(feed.read_bytes(),validate=True).decode().splitlines()
if new == old or lines.count(old) != 1:
    sys.exit('本机节点与订阅不一致')
client['id'] = uid
lines[lines.index(old)] = new
updates = {cfg:json.dumps(data),link:new+'\n',sub:old_url.rsplit('/',1)[0]+'/'+newfeed.name+'\n',
           feed:base64.b64encode(('\n'.join(lines)+'\n').encode()).decode()}
def restart():
    subprocess.run(['systemctl','restart','xray-node','xray-sub'],check=True)
    time.sleep(1)
    for unit in ('xray-node','xray-sub'):
        subprocess.run(['systemctl','is-active','--quiet',unit],check=True)
with tempfile.TemporaryDirectory(dir='.') as tmp:
    root = Path(tmp)
    for path,text in updates.items():
        os.link(path,root/(path.name+'.bak'))
        staged = root/path.name
        staged.write_text(text)
        stat = path.stat()
        os.chown(staged,stat.st_uid,stat.st_gid)
        staged.chmod(stat.st_mode & 0o777)
    subprocess.run(['./xray','run','-test','-c',str(root/cfg.name)],check=True)
    try:
        # Remove the old endpoint before introducing new credentials.
        feed.unlink()
        for dest in updates:
            os.replace(root/dest.name,newfeed if dest == feed else dest)
        restart()
    except BaseException:
        newfeed.unlink(missing_ok=True)
        for dest in updates:
            os.replace(root/(dest.name+'.bak'),dest)
        restart()
        raise
PY
}
uninstall_node() {
  local answer
  [[ -f "$base/config.json" && -f "$base/serve.py" && -x "$base/xray" ]] || return 1
  if [[ ${1:-} != --yes ]]; then
    read -r -p '删除本机节点、订阅和配置？输入 DELETE 确认 ' answer
    [[ $answer == DELETE ]] || { echo 已取消; return 0; }
  fi
  systemctl disable --now xray-renew.timer
  systemctl stop xray-renew.service
  systemctl disable --now xray-node.service xray-sub.service
  rm -f /etc/systemd/system/{xray-node.service,xray-sub.service,xray-renew.service,xray-renew.timer}
  systemctl daemon-reload
  if id xraynode >/dev/null 2>&1; then userdel xraynode; fi
  rm -rf -- "$base"
  rm -f /usr/local/bin/xray-node
  echo '卸载完成。保留 /etc/letsencrypt 中的证书和系统依赖。'
}
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0
case ${1:-} in
 upgrade)
  [[ $EUID == 0 && -f "$base/config.json" && -f "$base/sub" ]] || exit 1
  if ! command -v qrencode >/dev/null; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y qrencode
  fi
  install -m 700 "$0" /usr/local/bin/xray-node.new
  mv -f /usr/local/bin/xray-node.new /usr/local/bin/xray-node
  echo '管理命令已更新，原节点和订阅不变'
  exit ;;
 clash|singbox|link|sub) address "$1"; exit ;;
 info) show_node; exit ;;
 qr) qr "${2:-clash}"; exit ;;
 status) cd "$base"; node_status; exit ;;
 reset) cd "$base"; reset_credentials; show_node; exit ;;
 uninstall) uninstall_node "${2:-}"; exit ;;
 port) cd "$base"; change_port "${2:?用法 xray-node port 23456}"; exit ;;
 join) join_code join; exit ;;
 pack) join_code pack "${2:?需要 A 的公钥}"; exit ;;
 add) cd "$base"; shift; [[ $# -le 1 ]] || exit 2; add_node "$@"; exit ;;
 merge)
  cd "$base"
  if [[ -t 0 ]]; then
    read -rsp '粘贴 B 的 vless:// 链接并回车（隐藏输入） ' b; echo
    read -rsp '粘贴 C 的 vless:// 链接并回车（隐藏输入） ' c; echo
    [[ -n $b && -n $c && $b != "$c" && $b != "$(cat link)" && $c != "$(cat link)" ]] || { echo '需要两个不同的外部节点'; exit 1; }
    printf '%s\n' "$b" "$c" | merge >/dev/null
    info
  else
    merge
  fi
  exit ;;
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
 *) echo 'Usage: node.sh install [--port N] [IPv4] [email] | link | sub | clash | singbox | join | pack PUBLIC_KEY | add [URL|CODE] | merge | info | qr | status | reset | port N | upgrade | uninstall'; exit 2 ;;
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
apt-get install -y python3-venv curl unzip ca-certificates openssl qrencode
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
show_node
