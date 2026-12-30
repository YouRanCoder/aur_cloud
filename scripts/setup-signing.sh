#!/usr/bin/env bash
# 在 T3300KA（Arch）上运行一次：生成签名密钥 → 写入 GitHub Secret → 让 pacman 信任 → 配置软件源
# 依赖：gnupg、github-cli（sudo pacman -S github-cli），并已执行 gh auth login
set -euo pipefail

REPO="YouRanCoder/aur_cloud"
NAME="aur-cloud"
CONF_BLOCK="[aur-cloud]
SigLevel = Required
Server = https://github.com/$REPO/releases/download/repo"

command -v gh >/dev/null || { echo "请先安装 github-cli 并 gh auth login"; exit 1; }
gh auth status >/dev/null || { echo "请先 gh auth login"; exit 1; }

if ! gpg --list-secret-keys "$NAME" >/dev/null 2>&1; then
  echo "==> 生成专用签名密钥"
  gpg --batch --passphrase '' --quick-gen-key "$NAME <aur-cloud@localhost>" ed25519 sign never
fi

echo "==> 写入 GitHub Secret GPG_PRIVATE_KEY"
gpg --armor --export-secret-keys "$NAME" | gh secret set GPG_PRIVATE_KEY --repo "$REPO"

echo "==> 让 pacman 信任公钥"
gpg --armor --export "$NAME" | sudo pacman-key --add -
sudo pacman-key --lsign-key "$NAME"

if ! grep -q '^\[aur-cloud\]' /etc/pacman.conf; then
  echo "==> 追加软件源到 /etc/pacman.conf"
  printf '\n%s\n' "$CONF_BLOCK" | sudo tee -a /etc/pacman.conf >/dev/null
fi

echo "==> 触发云端编译"
gh workflow run build.yml --repo "$REPO"
echo "完成。等 Actions 跑完后执行: sudo pacman -Syu fcitx5-osk-git"
