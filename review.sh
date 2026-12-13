#!/usr/bin/env bash
set -euo pipefail
rev=66e04223735ba551762fa08cf46dce57827bc6c6
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
git init -q "$dir"
git -C "$dir" fetch -q --depth=1 https://github.com/233boy/Xray.git "$rev"
git -C "$dir" show "$rev:install.sh" > "$dir/install.sh"
cd "$dir"
echo 'eac3ee66822f71d96b939c6a5207cb4209f2ce75e7a527f066abd72c0d4e1c61  install.sh' | shasum -a 256 -c -
grep -nE 'EUID|no-check-certificate|releases/|_wget |unzip |load |install_service|add hy2|bashrc' install.sh
