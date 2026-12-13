# xray-node

适用于独立的 Debian 12 或 Ubuntu 24.04 服务器，需 Python 3、systemd、固定公网 IPv4、amd64 或 arm64。预留 TCP 80 给证书验证、8443 给 HTTPS 订阅，VLESS TLS 默认随机选取一个空闲 TCP 端口（49152–65535）。先确认没有旧服务占用这些端口。脚本不会修改防火墙。

## Debian 12 一键安装

在每台新服务器的 root 终端运行，无需填写 IP 或邮箱。要求已安装 curl、python3，执行即表示同意 Let's Encrypt 服务条款。

```bash
f=$(mktemp) && curl -fsSL https://raw.githubusercontent.com/xfs1990/xray-node/main/node.sh -o "$f" && bash "$f" install && rm -f "$f"
```

安装结束会显示实际端口，只需放行选中的端口和 80、8443，无需开放整个范围。重启或续期不会改变端口。指定端口不可用时安装会停止。

自定义 VLESS 入站端口（示例 23456），请在防火墙和安全组放行所选 TCP 端口。80 和 8443 仍需保留。若 443 不用于其他服务，无需放行。

```bash
f=$(mktemp) && curl -fsSL https://raw.githubusercontent.com/xfs1990/xray-node/main/node.sh -o "$f" && bash "$f" install --port 23456 && rm -f "$f"
```

安装后用 `sudo xray-node port 23456` 修改。服务会短暂重启，UUID 和订阅地址保持不变。刷新客户端订阅即可。如果其他服务器合并过该节点，请在那边重新合并。旧版可下载新版 node.sh 后用 `sudo bash node.sh port 23456`，无需重装。

默认使用路由选出的本机公网 IPv4。若无公网地址，依次尝试通过 api.ipify.org 和 checkip.amazonaws.com 查询出口 IPv4。多 IP 或 NAT 环境请核实该地址能接收入站连接。默认无邮箱注册，可使用 `bash node.sh install me@example.org`，或 `bash node.sh install 公网IPv4 [邮箱]` 手动指定。

安装会创建系统用户、安装依赖和启用服务，末尾输出订阅 URL。

    sudo bash node.sh install

查看订阅用 sudo xray-node sub，查看单节点用 sudo xray-node link。链接等同于密码。客户端需支持 Base64 格式的 VLESS URI 列表，开启 TLS 和证书验证。

## 已安装节点升级

在每台旧节点的 root 终端运行。只更新管理脚本并补装 qrencode，保留 Xray、端口、凭据和订阅。

```bash
f=$(mktemp) && curl -fsSL https://raw.githubusercontent.com/xfs1990/xray-node/main/node.sh -o "$f" && bash "$f" upgrade && rm -f "$f"
```

| 命令 | 用途 |
|---|---|
| xray-node info | 查看通用、Clash 和 sing-box 地址，安装完成后也会显示 |
| xray-node qr | 在终端本地生成 Clash 订阅二维码 |
| xray-node qr singbox | 显示 sing-box 配置二维码，可将 singbox 换成 sub 或 link |
| xray-node status | 检查服务、定时器、端口、节点数和本地证书有效期，不显示密钥 |
| xray-node reset | 轮换本机 UUID 和订阅密钥并短暂重启，保留合并的外部节点。旧链接失效，所有客户端需重新导入 |
| xray-node uninstall | 输入 DELETE 确认后删除本机服务、程序、专用用户和 /opt/xray-node 全部配置。保留系统依赖和 /etc/letsencrypt，--yes 跳过确认 |

二维码包含访问凭据，请勿分享截图。扫码导入需要客户端支持对应格式。

## 逐台加入订阅（推荐）

在保存订阅的 A 上升级管理脚本后，运行 `xray-node join`。如果 A 的 SSH 端口是 2222，就运行 `xray-node join 2222`。把输出的同一行命令分别复制到 B、C 的 root 终端执行。B、C 只需要已有的 `xray-node link` 命令。每次加入后刷新 A 的订阅，无需重启。

命令通过 SSH 标准输入发送本机链接，不包含 UUID 或订阅密钥。仅在可信的 B、C 已能以 root 身份 SSH 登录 A 时使用，首次连接先核对主机指纹。不要为此开放 root 登录或把私钥复制到其他节点。如果平时只从自己的电脑管理 VPS，可以从本机执行以下命令（替换 SSH 别名）。

```bash
ssh B /usr/local/bin/xray-node link | ssh A /usr/local/bin/xray-node add
```

也可以在 A 执行 `xray-node add`，手动粘贴一条 B 或 C 的 `xray-node link` 输出。按 IPv4 追加或更新，不允许覆盖 A 本机。外部节点改端口或重置后重新加入一次即可。节点更换 IP 时建议用下面的全量合并移除旧记录。

## 全量合并三台节点

1. 选一台可信节点 A 保存订阅。若 A 的旧地址已泄露，先执行 `xray-node reset`。
2. 在 B、C 分别运行 `xray-node link`，各取一条完整的 vless:// 链接。
3. 在 A 的交互终端运行 `xray-node merge`，依次粘贴 B 和 C 的链接，每条按一次回车。输入时不回显。每次合并会替换原来的外部节点列表。
4. 在 A 用 `xray-node status` 确认节点数为 3。手机导入 A 的 Clash 地址，NAS 使用 A 的 sing-box 地址。已订阅 A 且地址未变时刷新即可。

A 保存三个节点的凭据，客户端直接连接所选节点。B 或 C 改端口或重置后，需要重新合并。如果曾泄露合并订阅的内容，三台都要重置。仅支持本脚本生成的不同 IPv4 节点。

也可以用 SSH 自动合并。在本机配置好三台服务器的 SSH 别名 A、B、C 和免交互 sudo 后执行以下一行。A 会保存所有节点凭据，更新节点后需重新合并。

    b=$(ssh B sudo -n xray-node link) && c=$(ssh C sudo -n xray-node link) && printf '%s\n' "$b" "$c" | ssh A sudo -n xray-node merge

每 6 小时检查续期，证书变化时重启两个服务，连接会短暂中断。查看状态用 systemctl status xray-node xray-sub xray-renew.timer 和 journalctl -u xray-renew。上线后用 curl -fsS 检查订阅地址，勿关闭证书验证。检查 TLS 用 openssl s_client -connect IP:PORT -verify_ip IP -verify_return_error，替换 IP 和 PORT。

本地测试用 bash test.sh。历史安装脚本审查见 [AUDIT.md](AUDIT.md)。

| 命令 | 输出 |
|---|---|
| xray-node sub | 通用 Base64 VLESS 订阅 |
| xray-node clash | Clash Meta / Mihomo 配置地址，使用 JSON 兼容的 YAML 语法 |
| xray-node singbox | sing-box JSON 配置地址，默认监听本机 127.0.0.1 的 7890 端口 |
| xray-node link | 单条 vless 链接 |

Clash 和 sing-box 是完整配置，建议新建配置导入，以免替换已有规则。NAS 上的本机代理只供该网络命名空间内的应用使用。合并后在 A 上重新查看对应地址即可。订阅口令和 UUID 仅在服务器生成，请勿上传或分享。
