#!/usr/bin/env bash
###############################################################################
# ---- cli更新名单 ------------------------------------------------------------
CLI_NAME=()
CLI_NAME=(
# --- 需要更新的目录 ---
"common" "noble" "resolute" "sid" "trixie"
)

#cli目录地址
cli_path="build/config/cli"
new_cli_path="new_main/config/cli"

#克隆最新版的armbian库
git clone --depth 1 --single-branch --branch main https://github.com/armbian/build.git new_main

for k in "${CLI_NAME[@]}"; do
  #if [[ "$base" == *"$k"* ]]; then
	#echo "    disable: ${base}"
	#disabled=$((disabled+1))
	#break
  #fi
  rm -rf $cli_path/$k/*
  cp -rfp ./new_main/$new_cli_path/$k/* $cli_path/$k/
done

rm -rf build/packages/bsp/common/*
cp -rfp ./new_main/packages/bsp/common/* build/packages/bsp/common/

rm -rf build/lib/*
cp -rfp ./new_main/lib/* build/lib/

cp  -rfp ./new_main/VERSION  build/VERSION

rm -rf new_main