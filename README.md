# aur_cloud

> 本仓库为 **华硕 T3300KA（Intel N6000）** 定制：编译参数保持通用 x86-64，不使用 `-march=native`，因为云端 CPU 支持 AVX2 而 N6000 不支持。

用 GitHub Actions 云端编译 AUR 包，发布为 GitHub Releases 上的 pacman 软件源。
本地（华硕 T3300KA / N6000）只需 `pacman -Syu`，不再本地编译。

> 命名注意：GitHub 仓库名是 `aur_cloud`（下划线）；pacman 软件源名是 `aur-cloud`（连字符），后者必须与数据库文件名 `aur-cloud.db` 一致。

## 工作原理

1. 每天北京时间 03:00（或修改 `packages.txt` / `scripts/` / workflow，或手动触发）运行 workflow
2. 从 Release `repo` 下载现有数据库，在 `archlinux:base-devel` 容器中检查 `packages.txt` 里每个包：
   - 普通包：对比 AUR 版本和仓库中的版本
   - `-git` 等 VCS 包：拉取源码运行 `pkgver()` 得到真实版本再对比
3. 只编译有更新的包（AUR 依赖由 paru 自动一起编译）；没有更新则跳过
4. 对包和数据库进行 GPG 签名，用 `repo-add` 更新数据库
5. 上传到 tag 为 `repo` 的 Release，并删除数据库不再引用的旧版本文件

局限：只比较包自身版本，不跟踪依赖库的升级。若官方库升级后已编译的包报找不到 `.so`，
到 Actions 手动运行并勾选 `force_rebuild` 重编即可。

## 部署步骤

### 1. 生成签名密钥并配置 Secret（必须，否则 workflow 报错）

在任意装有 GPG 的机器上（Windows 用 Gpg4win 也可以）：

```bash
# 生成无密码的专用签名密钥（仅用于这个软件源）
gpg --batch --passphrase '' --quick-gen-key "aur-cloud <aur-cloud@localhost>" ed25519 sign never

# 导出私钥（含 BEGIN/END 两行全部复制）
gpg --armor --export-secret-keys "aur-cloud"
```

打开 GitHub 仓库 **Settings → Secrets and variables → Actions → New repository secret**，
名称填 `GPG_PRIVATE_KEY`，内容粘贴私钥。添加后请删除本地导出的私钥文本。

### 2. 推送并运行

推送到 `main` 会自动触发；也可在 **Actions → Build AUR packages → Run workflow** 手动运行。
成功后仓库的 **Releases → repo** 里会有 `aur-cloud.db` 和各个 `.pkg.tar.zst`。

### 3. 在 Arch 上信任公钥

公钥在生成密钥的机器上导出（PowerShell 请用 `--output`，不要用 `>`，否则会变成 UTF-16）：

```bash
gpg --armor --output aur-cloud.asc --export "aur-cloud"
```

把 `aur-cloud.asc` 传到 Arch（局域网可用 `scp`，或直接复制文本内容），然后在 **Arch 上**执行：

```bash
sudo pacman-key --add aur-cloud.asc
sudo pacman-key --lsign-key "aur-cloud"
```

### 4. 添加软件源并安装

编辑 `/etc/pacman.conf`，在末尾加入（放在官方源后面）：

```ini
[aur-cloud]
SigLevel = Required
Server = https://github.com/YouRanCoder/aur_cloud/releases/download/repo
```

```bash
sudo pacman -Syu fcitx5-osk-git
```

## 添加新包

在 [packages.txt](packages.txt) 里加一行 AUR 包名并推送，workflow 会自动编译并发布。

## 常见问题

- **pacman 报 404**：检查 `Server` 地址。仓库名是 `aur_cloud`（下划线），末尾不要加 `/` 或文件名。
  可用 `curl -sI -L https://github.com/YouRanCoder/aur_cloud/releases/download/repo/aur-cloud.db | head -n 1` 验证，应返回 200。
- **签名相关错误**：确认已执行 `pacman-key --add` 和 `--lsign-key`，且 Secret 中的私钥与导入的公钥是同一把。
- **`Illegal instruction`**：说明包用了 N6000 不支持的指令集，请勿改成 `-march=native`。

## 注意事项

- 从 `packages.txt` 删掉某个包后，它不会自动从仓库移除（因为可能是别的包的依赖）
- 公开仓库 60 天没有提交时，GitHub 会暂停定时任务，到 Actions 页面重新启用即可
