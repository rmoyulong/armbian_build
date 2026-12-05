#!/usr/bin/env bash
###############################################################################
# restore-symlinks.sh
#
# 用途：修复「把仓库打包下载到本地再 git push」造成的两种损坏：
#   1) 仓库内全部符号链接(symlink)被压平成普通文本文件
#      —— 文件内容变成了链接目标字符串，例如config/cli/noble/debootstrap/packages
#         的内容是 "../../common/debootstrap/packages"
#   2) 可执行位(100755)丢失，变成 100644
#
# 原理：从「源仓库」用 git 读出 mode=120000 的路径清单，
#       在你的仓库里把这些路径按当前文件内容重建为真正的符号链接。
#
# 用法（必须在 Linux / WSL / GitHub Actions 等具备符号链接能力的环境运行）：
#   ./restore-symlinks.sh [仓库目录] [源仓库URL] [源分支]
# 默认：./restore-symlinks.sh . https://github.com/zhonghui3/build.git main
#
# 运行后不会自动提交；请自行 git add / commit / push。
###############################################################################
set -euo pipefail

REPO_DIR="${1:-$PWD}"
SRC_URL="${2:-https://github.com/zhonghui3/build.git}"
SRC_BRANCH="${3:-main}"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

echo "== 0) 环境自检 =="
if [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]]; then
	echo "[WARN] 检测到 Windows Git Bash/MSYS，创建符号链接多半会失败。"
	echo "       请改用 WSL（Ubuntu）或 Linux 机器 / GitHub Actions 运行本脚本。"
fi

cd "${REPO_DIR}"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "[ERR] ${REPO_DIR} 不是 git 仓库" >&2; exit 1; }

# 让 git 按符号链接方式工作（Linux 默认即 true；Windows 需开发者模式 + 管理员）
git config core.symlinks true || true
if [[ "$(git config --bool core.symlinks || echo true)" != "true" ]]; then
	echo "[ERR] core.symlinks 不是 true，无法创建符号链接。Windows 请在 WSL 里执行。" >&2
	exit 1
fi

echo "== 1) 从源仓库提取符号链接 / 可执行位清单 =="
git clone --quiet --depth 1 --branch "${SRC_BRANCH}" "${SRC_URL}" "${WORK}/src"
git -C "${WORK}/src" ls-tree -r HEAD | awk '$1=="120000"{print $4}' > "${WORK}/symlinks.txt"
git -C "${WORK}/src" ls-tree -r HEAD | awk '$1=="100755"{print $4}' > "${WORK}/execs.txt"
echo "   源仓库符号链接: $(wc -l < "${WORK}/symlinks.txt") 个；可执行文件: $(wc -l < "${WORK}/execs.txt") 个"

echo "== 2) 把普通文件还原为符号链接 =="
restored=0 skipped=0
while IFS= read -r p; do
	[[ -z "${p}" ]] && continue
	if [[ -L "${p}" ]]; then continue; fi          # 本来就是符号链接，跳过
	if [[ ! -f "${p}" ]]; then skipped=$((skipped+1)); continue; fi

	tgt="$(cat "${p}")"
	if [[ "${tgt}" == *$'\n'* || -z "${tgt}" ]]; then
		echo "   [跳过] 内容不像链接目标: ${p}"
		skipped=$((skipped+1)); continue
	fi
	rm -f "${p}"
	ln -s "${tgt}" "${p}"
	restored=$((restored+1))
done < "${WORK}/symlinks.txt"
echo "   已还原: ${restored} 个；跳过: ${skipped} 个"

echo "== 3) 恢复可执行位 =="
while IFS= read -r p; do
	if [[ -f "${p}" ]]; then chmod +x "${p}"; fi
done < "${WORK}/execs.txt"

echo "== 4) 暂存并校验（下面两个数字应分别为 99 与 100755）=="
git add -A
echo "   已暂存的符号链接数(应为 99): $(git ls-files -s | awk '$1=="120000"' | wc -l)"
echo "   compile.sh 的 mode(应为 100755): $(git ls-files -s compile.sh | awk '{print $1}')"
echo "   变更文件数: $(git status --short | wc -l)"
echo
echo "全部完成（改动已暂存，尚未提交）。接着执行："
echo "   git status --short | head && git commit -m 'fix: restore symlinks lost in migration' && git push"
