#!/usr/bin/env bash
set -euo pipefail
source ./node.sh
dir=$(mktemp -d)
sed -n "/^cat > serve.py/,/^PY$/p" node.sh | sed '1d;$d;s/0.0.0.0/127.0.0.1/' > "$dir/serve.py"
cp node.sh "$dir/node.sh"
cd "$dir"
trap 'if [[ -n ${pid:-} ]]; then kill "$pid"; fi; rm -rf "$dir"' EXIT
chosen=$(select_vless_port)
(( chosen >= 49152 && chosen <= 65535 ))
[[ $(select_vless_port "$chosen") == "$chosen" ]]
render 192.0.2.1 12345678-1234-1234-1234-123456789abc secret "$chosen"
grep -q ":$chosen?" link
grep -q '"port":'"$chosen" config.json
(sed 's/192.0.2.1/192.0.2.2/g;s/192.0.2.2/192.0.2.2/g' link; sed 's/192.0.2.1/192.0.2.3/g' link) | (merge)
openssl req -new -x509 -nodes -newkey rsa:2048 -subj /CN=localhost -keyout privkey.pem -out fullchain.pem 2>/dev/null
python3 serve.py &
pid=$!
sleep 1
if select_vless_port 8443 2>/dev/null; then exit 1; fi
python3 - <<'PY'
import socket, subprocess
with socket.socket() as sock:
    sock.bind(('0.0.0.0',0))
    port = str(sock.getsockname()[1])
    result = subprocess.run(['bash','-c','source "$1"; select_vless_port "$2"','test','node.sh',port],capture_output=True)
    assert result.returncode and port.encode() in result.stderr and not result.stdout
PY
curl --noproxy '*' -kfsS https://127.0.0.1:8443/secret | python3 -c 'import base64,sys,json; assert len(set(base64.b64decode(sys.stdin.read()).splitlines()))==3; assert json.load(open("config.json"))["inbounds"][0]["streamSettings"]["security"]=="tls"'
[[ $(curl --noproxy '*' -ks -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/wrong) == 404 ]]
echo PASS
curl --noproxy '*' -kfsS https://127.0.0.1:8443/secret/clash | python3 -c 'import json,sys; p=json.load(sys.stdin)["proxies"]; assert len(p)==3 and all(i["tls"] and not i["skip-cert-verify"] for i in p)'
curl --noproxy '*' -kfsS https://127.0.0.1:8443/secret/singbox | python3 -c 'import json,sys; p=json.load(sys.stdin)["outbounds"]; assert len(p)==4 and all(i["tls"]["enabled"] for i in p[1:])'
route_ipv4() { echo 8.8.8.8; }
install_options
[[ $ip == 8.8.8.8 && ${contact[0]} == --register-unsafely-without-email ]]
install_options test@example.org
[[ $ip == 8.8.8.8 && ${contact[*]} == '-m test@example.org' ]]
install_options 1.1.1.1 test@example.org
[[ $ip == 1.1.1.1 && ${contact[*]} == '-m test@example.org' ]]
route_ipv4() { echo 10.0.0.1; }
curl() { [[ $* == *ipify* ]] && echo invalid || echo 9.9.9.9; }
install_options
[[ $ip == 9.9.9.9 ]]
curl() { return 1; }
if install_options 2>/dev/null || install_options 127.0.0.1 2>/dev/null; then exit 1; fi
echo 'IP and email tests passed'
for invalid in 0 80 8443 65536 001 bad; do
  if validate_port "$invalid" 2>/dev/null; then exit 1; fi
done
unset -f curl
render 192.0.2.1 12345678-1234-1234-1234-123456789abc secret 23456
grep -q ':23456?' link
sed 's/192.0.2.1/192.0.2.2/g;s/:23456?/:443?/' link | (merge)
printf '#!/bin/sh\nexit 0\n' > xray
cat > systemctl <<'MOCK'
#!/bin/sh
if [ -f fail ]; then rm fail; exit 1; fi
if grep -q '"port":23456' config.json; then exit 0; fi
python3 -c 'import socket,sys;s=socket.socket();s.bind(("127.0.0.1",int(sys.argv[1])));s.listen();s.accept()' "$testport" &
MOCK
chmod +x xray systemctl
export PATH="$PWD:$PATH"
export testport=$(python3 -c 'import socket;s=socket.socket();s.bind(("",0));print(s.getsockname()[1])')
touch fail
if change_port "$testport" 2>/dev/null; then exit 1; fi
grep -q '"port":23456' config.json
[[ ! -f fail ]]
change_port "$testport"
grep -q ":$testport?" link
for format in clash singbox; do
  curl --noproxy '*' -kfsS "https://127.0.0.1:8443/secret/$format" | python3 -c 'import json,sys,os; d=json.load(sys.stdin); assert ([p["port"] for p in d["proxies"]] if "proxies" in d else [p["server_port"] for p in d["outbounds"][1:]])==[int(os.environ["testport"]),443]'
done
echo 'Port tests passed'
# Exercise the CLI in a sandbox, including the service restart failure path.
kill "$pid"
wait "$pid" || true
pid=
base=$PWD
cat > systemctl <<'MOCK'
#!/bin/sh
if [ -f fail ]; then rm fail; exit 1; fi
echo "$*" >> actions
if [ "$1" = is-active ]; then echo active; fi
MOCK
chmod +x systemctl
render 192.0.2.1 12345678-1234-1234-1234-123456789abc secret 23456
(sed 's/192.0.2.1/192.0.2.2/g' link; sed 's/192.0.2.1/192.0.2.3/g' link) | merge >/dev/null
# Two independent senders, one recipient, no network.
base=$PWD
mkdir -p venv/bin B C
printf '#!/bin/sh\nexec python3 "$@"\n' > venv/bin/python
chmod +x venv/bin/python
ln -s ../venv B/venv
ln -s ../venv C/venv
invite=$(join_code join)
[[ $invite == "xray-node pack "* && $(join_code join) == "$invite" ]]
pub=${invite##* }
merge </dev/null >/dev/null
sed 's/192.0.2.1/192.0.2.2/g' link > B/link
sed 's/192.0.2.1/192.0.2.3/g' link > C/link
code=$(base="$PWD/B" join_code pack "$pub")
[[ $code == xnode://v1/* && $code != *192.0.2* ]]
add_node "$code"
base="$PWD/C" join_code pack "$pub" | add_node
if base="$PWD/B" join_code join >/dev/null && base="$PWD/B" join_code open "$code" 2>/dev/null; then exit 1; fi
if add_node "${code}A" 2>/dev/null; then exit 1; fi
sed 's/192.0.2.1/192.0.2.2/g;s/:23456?/:32345?/' link > B/link
base="$PWD/B" join_code pack "$pub" | add_node
python3 -c 'import base64; d=base64.b64decode(open("web/secret","rb").read()).splitlines(); assert len(d)==3 and b"192.0.2.2:32345" in d[1] and b"192.0.2.3:23456" in d[2]'
cp web/secret saved
if add_node "$(join_code pack "$pub")" 2>/dev/null || add_node <<< invalid 2>/dev/null; then exit 1; fi
cmp saved web/secret
# Simulate a public HTTPS subscription without contacting a real node.
mkdir mock
cat > mock/sitecustomize.py <<'PY'
import http.client,ssl,base64
class Remote:
    def __init__(self,host,port,timeout,context):
        assert host=="8.8.8.8" and port==8443 and context.check_hostname and context.verify_mode==ssl.CERT_REQUIRED
    def request(self,method,path):
        assert method=="GET"
        self.status = 200 if path=="/"+"a"*64 else 302
    def getresponse(self): return self
    def read(self,n):
        return base64.b64encode(open("link","rb").read().replace(b"192.0.2.1",b"8.8.8.8")+open("B/link","rb").read())
    def close(self): pass
http.client.HTTPSConnection=Remote
PY
url=https://8.8.8.8:8443/$(printf 'a%.0s' {1..64})
PYTHONPATH="$PWD/mock" add_node "$url"
PYTHONPATH="$PWD/mock" add_node <<< "$url"
python3 -c 'import base64; d=base64.b64decode(open("web/secret","rb").read()).splitlines(); assert len(d)==4 and b"8.8.8.8" in d[-1]'
for bad in "$url/clash" "${url%a}b" "${url/8.8.8.8/127.0.0.1}"; do
  if PYTHONPATH="$PWD/mock" add_node "$bad" 2>/dev/null; then exit 1; fi
done
cp saved web/secret
cp web/secret previous
touch fail
if (reset_credentials) 2>/dev/null; then exit 1; fi
cmp previous web/secret
[[ $(address clash) == https://192.0.2.1:8443/secret/clash ]]
reset_credentials
[[ ! -f web/secret && $(address sub) != */secret ]]
python3 - <<'PY'
import base64,json,pathlib
from pathlib import Path
new=base64.b64decode((Path('web')/Path(Path('sub').read_text().strip()).name).read_bytes()).decode().splitlines()
old=base64.b64decode(Path('previous').read_bytes()).decode().splitlines()
assert len(new)==3 and old[1:]==new[1:] and new[0]!=old[0]
assert new[0]==Path('link').read_text().strip()
assert json.load(open('config.json'))['inbounds'][0]['settings']['clients'][0]['id'] in new[0]
PY
python3 serve.py &
pid=$!
sleep 1
[[ $(curl --noproxy '*' -ks -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/secret/clash) == 404 ]]
curl --noproxy '*' -kfsS "https://127.0.0.1:8443/$(basename "$(cat sub)")/clash" | python3 -c 'import json,sys; assert len(json.load(sys.stdin)["proxies"])==3'
node_status | grep '剩余'
qrencode() { cat; }
for mode in clash singbox sub link; do [[ $(qr "$mode") == "$(address "$mode")" ]]; done
[[ $(info | grep -c https) == 3 ]]
summary=$(show_node)
[[ $summary == *"$(address link)"* && $summary == *"$(address singbox)"* ]]
[[ $(grep -Fc "$(address clash)" <<< "$summary") == 2 ]]
[[ $(tail -1 <<< "$summary") == "xray-node add '$(address sub)'" ]]
qrencode() { return 1; }
[[ $(show_node 2>/dev/null | tail -1) == "xray-node add '$(address sub)'" ]]
echo 'Install summary and QR fallback passed'
# Redirect every absolute deletion path to disposable fixtures.
mkdir -p sandbox/{units,bin,node}
touch sandbox/units/{xray-node.service,xray-sub.service,xray-renew.service,xray-renew.timer,unrelated}
touch sandbox/bin/xray-node sandbox/node/{config.json,serve.py,xray}
chmod +x sandbox/node/xray
sed -e 's|/etc/systemd/system/|sandbox/units/|g' -e 's|/usr/local/bin/|sandbox/bin/|g' node.sh > sandbox/test-node
source sandbox/test-node
base=$PWD/sandbox/node
id() { return 1; }
userdel() { exit 1; }
uninstall_node <<< no
[[ -d $base ]]
uninstall_node --yes
[[ ! -e $base && ! -e sandbox/bin/xray-node && -f sandbox/units/unrelated && ! -f sandbox/units/xray-sub.service ]]
echo 'Reset, QR input, status and sandbox uninstall passed'
