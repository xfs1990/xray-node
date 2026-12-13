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
