#!/bin/bash
#
# 一键归档并导出 IPA（需在 Mac 上运行，且已安装 Xcode）
#
# 用法：
#   ./build_ipa.sh                    # 默认 development（免费 Apple ID 可用）
#   ./build_ipa.sh adhoc               # Ad Hoc（需付费开发者账号）
#
# 前提：
#   1. 已执行 xcodegen generate 生成 CheryCarApp.xcodeproj
#   2. 已在 ExportOptions-*.plist 里把 YOUR_TEAM_ID 换成你的真实 Team ID
#

set -euo pipefail

cd "$(dirname "$0")"

MODE="${1:-development}"
case "$MODE" in
  development|adhoc) ;;
  *) echo "用法: $0 [development|adhoc]"; exit 1 ;;
esac

SCHEME="CheryCarApp"
ARCHIVE_PATH="build/${SCHEME}.xcarchive"
EXPORT_DIR="build/ipa-${MODE}"
PLIST="ExportOptions-${MODE}.plist"

if [ ! -d "${SCHEME}.xcodeproj" ]; then
  echo "==> 未找到 ${SCHEME}.xcodeproj，先执行 xcodegen generate"
  if ! command -v xcodegen >/dev/null 2>&1; then
    echo "未安装 xcodegen，请先执行: brew install xcodegen"
    exit 1
  fi
  xcodegen generate
fi

if grep -q "YOUR_TEAM_ID" "$PLIST"; then
  echo "!! ${PLIST} 里的 teamID 还是占位符 YOUR_TEAM_ID"
  echo "   请在 Xcode → Signing & Capabilities → Team 查看你的 Team ID 并填入"
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "未找到 xcodebuild，请先安装 Xcode（不是 Command Line Tools）"
  exit 1
fi

echo "==> 1/2 归档（Release，generic/platform=iOS）"
xcodebuild archive \
  -project "${SCHEME}.xcodeproj" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates

echo "==> 2/2 导出 IPA（method=${MODE}）"
rm -rf "$EXPORT_DIR"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$PLIST" \
  -exportPath "$EXPORT_DIR" \
  -allowProvisioningUpdates

echo
echo "==> 完成"
ls -lh "$EXPORT_DIR"/*.ipa 2>/dev/null || {
  echo "未找到 ipa，请检查上方 xcodebuild 输出"
  exit 1
}
echo
echo "把这个 ipa 用 Apple Configurator 2 或 Xcode → Devices 装到已注册 UDID 的设备上。"
echo "免费账号签名的 App 7 天后失效，需要重新执行本脚本。"
