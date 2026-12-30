#!/usr/bin/env bash
# 在 archlinux:base-devel 容器中运行（由 GitHub Actions 通过 docker run 调用）
#   /work/packages.txt  要编译的 AUR 包清单
#   /work/repo/         从 Release 下载的现有数据库（可能为空）
#   /work/upload/       输出：新编译的包 + 更新后的数据库
#   /work/meta/         输出：keep.txt（应保留的文件）、summary.md、failed.txt
set -euo pipefail

REPO_NAME="${REPO_NAME:-aur-cloud}"
FORCE_REBUILD="${FORCE_REBUILD:-false}"
WORK=/work
DB_DIR=$WORK/repo
OUT_DIR=$WORK/upload
META_DIR=$WORK/meta

log()  { echo -e "\033[1;34m==>\033[0m \033[1m$*\033[0m"; }
warn() { echo "::warning::$*"; }

# ---------------------------------------------------------------------------
# 第二阶段：以普通用户 builder 身份执行（makepkg 不允许 root）
# ---------------------------------------------------------------------------
builder_main() {
  cd /tmp

  # 1. 安装 paru（用于自动解决 AUR 依赖）
  log "安装 paru"
  git clone -q --depth 1 https://aur.archlinux.org/paru-bin.git /tmp/paru-bin
  (cd /tmp/paru-bin && makepkg -si --noconfirm --needed) || {
    warn "paru-bin 安装失败，改为从源码编译 paru"
    git clone -q --depth 1 https://aur.archlinux.org/paru.git /tmp/paru
    (cd /tmp/paru && makepkg -si --noconfirm --needed)
  }

  # 2. 读取仓库中现有的包版本
  declare -A REPO_VER=()
  if [[ -f $DB_DIR/$REPO_NAME.db.tar.gz ]]; then
    local dbtmp; dbtmp=$(mktemp -d)
    tar -xf "$DB_DIR/$REPO_NAME.db.tar.gz" -C "$dbtmp"
    for d in "$dbtmp"/*/; do
      [[ -f $d/desc ]] || continue
      local n v
      n=$(awk '/^%NAME%$/{getline; print; exit}' "$d/desc")
      v=$(awk '/^%VERSION%$/{getline; print; exit}' "$d/desc")
      REPO_VER[$n]=$v
    done
    log "现有仓库中共有 ${#REPO_VER[@]} 个包"
  else
    log "未找到现有数据库，将进行首次构建"
  fi

  # 3. 逐个检查是否需要编译
  local targets=() summary=()
  while IFS= read -r line || [[ -n $line ]]; do
    local pkg="${line%%#*}"
    pkg="$(echo "$pkg" | xargs)"          # 去掉首尾空白
    [[ -z $pkg ]] && continue

    local base
    base=$(curl -fsSL "https://aur.archlinux.org/rpc/v5/info?arg[]=$pkg" \
             | jq -r '.results[0].PackageBase // empty') || base=""
    if [[ -z $base ]]; then
      warn "AUR 上找不到包 $pkg，已跳过"
      summary+=("| $pkg | - | - | ❓ AUR 上不存在 |")
      continue
    fi

    local dir=/tmp/check/$base
    [[ -d $dir ]] || git clone -q --depth 1 "https://aur.archlinux.org/$base.git" "$dir"

    local new="" old="${REPO_VER[$pkg]:-}"
    (
      cd "$dir"
      # VCS 包（-git 等）的真实版本要拉取源码运行 pkgver() 才知道
      if [[ $base =~ -(git|svn|hg|bzr|fossil|darcs)$ ]]; then
        makepkg -od --noprepare --skippgpcheck >/dev/null 2>&1
      fi
      makepkg --printsrcinfo > .SRCINFO.new
    ) && new=$(awk '
        /^\tepoch = /  { e = $3 }
        /^\tpkgver = / { v = $3 }
        /^\tpkgrel = / { r = $3 }
        /^pkgname = /  { exit }
        END { printf "%s%s-%s", (e ? e ":" : ""), v, r }' "$dir/.SRCINFO.new") || new=""

    if [[ $FORCE_REBUILD == true || -z $old || -z $new ]] || (( $(vercmp "$new" "$old") > 0 )); then
      log "需要编译: $pkg  (${old:-无} -> ${new:-未知})"
      targets+=("$pkg")
      summary+=("| $pkg | ${old:-无} | ${new:-未知} | 🔨 待编译 |")
    else
      log "已是最新: $pkg  ($old)"
      summary+=("| $pkg | $old | $new | ✅ 已是最新 |")
    fi
  done < "$WORK/packages.txt"

  # 4. 编译
  local failed=()
  if (( ${#targets[@]} > 0 )); then
    for t in "${targets[@]}"; do
      log "开始编译 $t"
      if ! paru -S --noconfirm --skipreview "$t"; then
        echo "::error::$t 编译失败"
        failed+=("$t")
      fi
    done

    # 收集产物（包括顺带编译的 AUR 依赖、split package 的其他子包）
    find "$HOME/.cache/paru/clone" -name '*.pkg.tar.zst' ! -name '*-debug-*' \
      -exec cp -f {} "$OUT_DIR/" \;
  fi

  {
    echo "## AUR 编译结果"
    echo
    echo "| 包 | 仓库版本 | AUR 版本 | 状态 |"
    echo "|---|---|---|---|"
    printf '%s\n' "${summary[@]}"
    if (( ${#failed[@]} > 0 )); then
      echo
      echo "**编译失败：** ${failed[*]}"
    fi
  } > "$META_DIR/summary.md"
  printf '%s\n' "${failed[@]}" | sed '/^$/d' > "$META_DIR/failed.txt"

  shopt -s nullglob
  local pkgs=("$OUT_DIR"/*.pkg.tar.zst)
  if (( ${#pkgs[@]} == 0 )); then
    log "没有新的包需要发布"
    return 0
  fi

  # 5. 处理文件名：GitHub Release 会把 ':' 等字符替换成 '.'，提前改名保证数据库里的文件名一致
  cd "$OUT_DIR"
  for f in *.pkg.tar.zst; do
    local safe="${f//[^A-Za-z0-9._+-]/.}"
    [[ $f != "$safe" ]] && mv -f "$f" "$safe"
  done

  # 6. 可选：GPG 签名
  # 默认强制签名：没有私钥就直接失败，避免发布未签名的包
  log "导入 GPG 私钥并签名"
  echo "$GPG_PRIVATE_KEY" | gpg --batch --import
  local keyid
  keyid=$(gpg --list-secret-keys --with-colons | awk -F: '/^sec/{print $5; exit}')
  [[ -n $keyid ]] || { echo "::error::GPG 私钥导入失败"; exit 1; }
  for f in *.pkg.tar.zst; do
    gpg --batch --yes --pinentry-mode loopback -u "$keyid" --detach-sign "$f"
  done
  local sign_args=(--sign --key "$keyid")

  # 7. 更新数据库
  log "更新仓库数据库"
  cp -f "$DB_DIR/$REPO_NAME".db.tar.gz* "$DB_DIR/$REPO_NAME".files.tar.gz* . 2>/dev/null || true
  repo-add "${sign_args[@]}" "$REPO_NAME.db.tar.gz" *.pkg.tar.zst
  rm -f ./*.old ./*.old.sig

  # Release 不支持符号链接，替换为真实文件
  for l in "$REPO_NAME".db "$REPO_NAME".files "$REPO_NAME".db.sig "$REPO_NAME".files.sig; do
    [[ -L $l ]] && cp --remove-destination "$(readlink -f "$l")" "$l"
  done

  # 8. 记录数据库引用的全部文件，用于清理 Release 中的旧版本
  tar -xOf "$REPO_NAME.db.tar.gz" --wildcards '*/desc' \
    | awk '/^%FILENAME%$/{getline; print; print $0 ".sig"}' > "$META_DIR/keep.txt"

  log "完成，待上传文件："
  ls -lh "$OUT_DIR"
}

if [[ ${1:-} == builder ]]; then
  builder_main
  exit 0
fi

# ---------------------------------------------------------------------------
# 第一阶段：root 初始化容器环境
# ---------------------------------------------------------------------------
if [[ -z ${GPG_PRIVATE_KEY:-} ]]; then
  echo "::error::未设置 GPG_PRIVATE_KEY（仓库 Settings → Secrets → Actions），按 README 生成密钥后重试"
  exit 1
fi

log "初始化 pacman"
pacman-key --init >/dev/null
pacman-key --populate archlinux >/dev/null
pacman -Syu --noconfirm --needed git jq curl sudo

# 只调整并行数并关闭 debug 包；CFLAGS 保持 Arch 默认的 -march=x86-64 -mtune=generic，
# 切勿改成 -march=native：云端 CPU 支持 AVX2，而 N6000 不支持，会导致 Illegal instruction
sed -i \
  -e "s/^#\?MAKEFLAGS=.*/MAKEFLAGS=\"-j$(nproc)\"/" \
  -e '/^OPTIONS=/s/\([( ]\)debug/\1!debug/' \
  /etc/makepkg.conf

useradd -m builder
echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder
mkdir -p "$DB_DIR" "$OUT_DIR" "$META_DIR"
chown -R builder:builder "$OUT_DIR" "$META_DIR"

export REPO_NAME FORCE_REBUILD GPG_PRIVATE_KEY="${GPG_PRIVATE_KEY:-}"
sudo -u builder -H --preserve-env=REPO_NAME,FORCE_REBUILD,GPG_PRIVATE_KEY \
  bash "$0" builder
