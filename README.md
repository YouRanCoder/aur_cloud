# aur-cloud

> 本仓库为 **华硕 T3300KA（Intel N6000）** 定制：编译参数保持通用 x86-64，不使用 `-march=native`，因为云端 CPU 支持 AVX2 而 N6000 不支持。

用 GitHub Actions 云端编译 AUR 包，发布为 GitHub Releases 上的 pacman 软件源。
本地（华硕 T3300KA / N6000）只需 `pacman -Syu`，不再本地编译。

## 工作原理

1. 每天北京时间 03:00（或修改 `packages.txt` / 手动触发）运行 workflow
2. 在 `archlinux:base-devel` 容器中检查 `packages.txt` 里每个包：
   - 普通包：对比 AUR 版本和仓库中的版本
   - `-git` 等 VCS 包：拉取源码运行 `pkgver()` 得到真实版本再对比
3. 只编译有更新的包（AUR 依赖由 paru 自动一起编译）
4. 用 `repo-add` 更新数据库，上传到 tag 为 `repo` 的 Release，并删除旧版本文件

## 首次使用

0. **先生成签名密钥并配置 Secret**（见下方「GPG 签名」，必须做，否则 workflow 会直接报错）
1. 在 GitHub 新建一个 **Public** 仓库 `aur-cloud`（公开仓库 Actions 不限时长，且是 4 核 16G 机器）
2. 推送本目录：
   ```bash
   git init && git add . && git commit -m init
   git branch -M main
   git remote add origin git@github.com:<你的用户名>/aur-cloud.git
   git push -u origin main
   ```
3. 推送后会自动触发编译，也可在 **Actions → Build AUR packages → Run workflow** 手动运行

## 在 Arch 上添加软件源

编辑 `/etc/pacman.conf`，在末尾加入（放在官方源后面）：

```ini
[aur-cloud]
SigLevel = Required
Server = https://github.com/<你的用户名>/aur-cloud/releases/download/repo
```

然后：

```bash
sudo pacman -Syu fcitx5-osk-git
```

## GPG 签名（默认强制开启）

```bash
# 1. 生成一个无密码的专用签名密钥（仅用于这个软件源）
gpg --batch --passphrase '' --quick-gen-key "aur-cloud <you@example.com>" ed25519 sign never

# 2. 导出私钥，粘贴到 GitHub 仓库 Settings → Secrets and variables → Actions → New secret
#    名称：GPG_PRIVATE_KEY
gpg --armor --export-secret-keys "aur-cloud"

# 3. 在本机让 pacman 信任这把公钥
gpg --armor --export "aur-cloud" > aur-cloud.asc
sudo pacman-key --add aur-cloud.asc
sudo pacman-key --lsign-key "aur-cloud"
```

完成后再推送/运行 workflow 即可。pacman.conf 中的 `SigLevel = Required` 表示包和数据库都必须有有效签名。

## 注意事项

- **不要**改成 `-march=native`：云端 CPU 支持 AVX2，N6000 不支持，会导致 `Illegal instruction`
- 从 `packages.txt` 删掉某个包后，它不会自动从仓库移除（因为可能是别的包的依赖）
- 公开仓库 60 天没有提交时，GitHub 会暂停定时任务，到 Actions 页面重新启用即可
