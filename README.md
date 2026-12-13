# xray-node

适用于独立的 Debian 12 或 Ubuntu 24.04 服务器，需 Python 3、systemd、固定公网 IPv4、amd64 或 arm64。预留 TCP 80 给证书验证、443 给 VLESS TLS、8443 给 HTTPS 订阅。先确认没有旧服务占用这些端口。脚本不会修改防火墙。

将 node.sh 复制到每台服务器。确认接受 Let's Encrypt 服务条款后，将下方示例地址和邮箱替换成自己的再执行。安装会创建系统用户、安装依赖和启用服务，末尾输出订阅 URL。

    sudo bash node.sh install 你的公网IPv4 你的邮箱

查看订阅用 sudo xray-node sub，查看单节点用 sudo xray-node link。链接等同于密码。客户端需支持 Base64 格式的 VLESS URI 列表，开启 TLS 和证书验证。

可选合并。在本机配置好三台服务器的 SSH 别名 A、B、C 和免交互 sudo 后执行以下一行。A 会保存所有节点凭据，更新节点后需重新合并。

    b=$(ssh B sudo -n xray-node link) && c=$(ssh C sudo -n xray-node link) && printf '%s\n' "$b" "$c" | ssh A sudo -n xray-node merge

每 6 小时检查续期，证书变化时重启两个服务，连接会短暂中断。查看状态用 systemctl status xray-node xray-sub xray-renew.timer 和 journalctl -u xray-renew。上线后用 curl -fsS 检查订阅地址，勿关闭证书验证。检查 443 用 openssl s_client -connect IP:443 -verify_ip IP -verify_return_error，替换两处 IP。

本地测试用 bash test.sh。历史安装脚本审查见 [AUDIT.md](AUDIT.md)。
