#!/bin/zsh
# 一键编译并安装到 iPhone（免费账号每 7 天运行一次续签）。
# 用法：scripts/reinstall.sh                  # 编译 Release 并安装
#      scripts/reinstall.sh --install-only   # 跳过编译，直接将已生成的 App 安装到设备
#      scripts/reinstall.sh --clean-profile  # 清除旧描述文件缓存并续签
#      scripts/reinstall.sh --generate       # 只生成 Xcode 工程
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

ROOT="${0:A:h:h}"
cd "$ROOT"

CONFIG="$ROOT/scripts/config.local"
if [[ ! -f "$CONFIG" ]]; then
  echo "缺少 scripts/config.local，请先复制 scripts/config.example 并填写。" >&2
  exit 1
fi
source "$CONFIG"
export DEVELOPMENT_TEAM BUNDLE_ID

command -v xcodegen >/dev/null || { echo "请先安装 xcodegen：brew install xcodegen" >&2; exit 1; }

BUILD_DIR="$ROOT/build"
mkdir -p "$BUILD_DIR"
APP="$BUILD_DIR/Build/Products/Release-iphoneos/Assistant.app"

INSTALL_ONLY=0
if [[ "${1:-}" == "--install-only" || "${1:-}" == "-i" ]]; then
  INSTALL_ONLY=1
fi

if [[ "$INSTALL_ONLY" -eq 0 ]]; then
  xcodegen generate --quiet
  [[ "${1:-}" == "--generate" ]] && { echo "已生成 Assistant.xcodeproj"; exit 0; }

  # 自动续签判断（方案 A）：
  # 1) 显式传 --clean-profile 时，强制全量清理描述文件与构建缓存；
  # 2) 普通安装时，若当前描述文件剩余有效期不足 6 天（距上次续签超 24 小时），
  #    仅清理旧 .mobileprovision 缓存并续满 7 天，保留编译中间产物以保持增量编译速度。
  FORCE_CLEAN_PROFILE=0
  NEED_RENEW_PROFILE=0
  if [[ "${1:-}" == "--clean-profile" ]]; then
    FORCE_CLEAN_PROFILE=1
    NEED_RENEW_PROFILE=1
  else
    CURRENT_EXPIRY_TS=0
    if [[ -f "$APP/embedded.mobileprovision" ]]; then
      CURRENT_EXPIRY_TS=$(python3 -c "
import plistlib, sys
try:
    with open('$APP/embedded.mobileprovision', 'rb') as f:
        content = f.read()
    s = content.find(b'<?xml')
    e = content.find(b'</plist>') + 8
    if s != -1 and e != -1:
        data = plistlib.loads(content[s:e])
        print(int(data['ExpirationDate'].timestamp()))
        sys.exit(0)
except Exception:
    pass
sys.exit(1)
" 2>/dev/null || echo 0)
    elif [[ -f "$BUILD_DIR/.profile_expiration_timestamp" ]]; then
      CURRENT_EXPIRY_TS=$(cat "$BUILD_DIR/.profile_expiration_timestamp" 2>/dev/null || echo 0)
    fi
    NOW_TS=$(date +%s)
    REMAINING_SEC=$((CURRENT_EXPIRY_TS - NOW_TS))
    if [[ "$CURRENT_EXPIRY_TS" -le 0 || "$REMAINING_SEC" -lt $((6 * 86400)) ]]; then
      NEED_RENEW_PROFILE=1
    fi
  fi

  if [[ "$NEED_RENEW_PROFILE" -eq 1 ]]; then
    if [[ "$FORCE_CLEAN_PROFILE" -eq 1 ]]; then
      echo "▶ 清理 Xcode 描述文件与编译缓存，强制申请最新 7 天签名…"
    else
      echo "▶ 当前签名剩余不足 6 天，顺手清理旧描述文件并续满 7 天（保留增量编译缓存）…"
    fi
    for pdir in "$HOME/Library/MobileDevice/Provisioning Profiles" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
      if [[ -d "$pdir" ]]; then
        find "$pdir" -name "*.mobileprovision" 2>/dev/null | while read -r p; do
          if grep -q "$BUNDLE_ID" "$p" 2>/dev/null; then
            rm -f "$p"
          fi
        done
      fi
    done
    if [[ "$FORCE_CLEAN_PROFILE" -eq 1 ]]; then
      rm -rf "$BUILD_DIR/Build/Intermediates.noindex" "$BUILD_DIR/Build/Products"
    elif [[ -d "$BUILD_DIR/Build/Products" ]]; then
      find "$BUILD_DIR/Build/Products" -name "embedded.mobileprovision" -delete 2>/dev/null || true
    fi

    if [[ -n "${WATCH_DEVICE_ID:-}" ]]; then
      echo "▶ 为 Apple Watch (${WATCH_DEVICE_ID}) 注册并更新签名描述文件…"
      xcodebuild \
        -project Assistant.xcodeproj \
        -scheme AssistantWatch \
        -configuration Release \
        -destination "id=$WATCH_DEVICE_ID" \
        -derivedDataPath "$BUILD_DIR" \
        -allowProvisioningUpdates \
        -quiet \
        DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
        BUNDLE_ID="$BUNDLE_ID" \
        build || true
    fi
  fi

  IOS_DEST="generic/platform=iOS"
  if [[ -n "${DEVICE_ID:-}" ]]; then
    IOS_DEST="id=$DEVICE_ID"
  fi

  echo "▶ 编译与签名中（首次约 1~2 分钟）…"
  xcodebuild \
    -project Assistant.xcodeproj \
    -scheme Assistant \
    -configuration Release \
    -destination "$IOS_DEST" \
    -derivedDataPath "$BUILD_DIR" \
    -allowProvisioningUpdates \
    -quiet \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
    BUNDLE_ID="$BUNDLE_ID" \
    build
fi

if [[ ! -d "$APP" ]]; then
  echo "❌ 未找到编译产物 $APP，请先执行完整编译：scripts/reinstall.sh" >&2
  exit 1
fi

echo "▶ 检查设备连接状态…"
DEVICE_CONNECTED=0
for i in {1..10}; do
  DEVICE_LINE=$(xcrun devicectl list devices 2>/dev/null | grep "$DEVICE_ID" || true)
  if echo "$DEVICE_LINE" | grep -Eq "connected|available \(paired\)"; then
    DEVICE_CONNECTED=1
    break
  fi
  if [[ "$i" -eq 1 ]]; then
    echo "⚠️ 手机当前处于休眠或锁屏状态，请点亮并解锁 iPhone 屏幕…"
  fi
  sleep 1.5
done

if [[ "$DEVICE_CONNECTED" -eq 0 ]]; then
  echo "❌ 设备 ${DEVICE_ID} 未处于在线解锁状态。请点亮解锁 iPhone，或插上 USB 数据线重试。" >&2
  exit 1
fi

echo "▶ 安装到设备 ${DEVICE_ID}…"
xcrun devicectl device install app --device "$DEVICE_ID" "$APP"

WATCH_APP="$BUILD_DIR/Build/Products/Release-watchos/AssistantWatch.app"
if [[ ! -d "$WATCH_APP" && -d "$APP/Watch/AssistantWatch.app" ]]; then
  WATCH_APP="$APP/Watch/AssistantWatch.app"
fi
if [[ -n "${WATCH_DEVICE_ID:-}" && -d "$WATCH_APP" ]]; then
  echo "▶ 同步安装 Apple Watch 应用到 ${WATCH_DEVICE_ID}…"
  xcrun devicectl device install app --device "$WATCH_DEVICE_ID" "$WATCH_APP" || echo "⚠️ Apple Watch 直装未完成（iPhone Watch App 会在后台自动同步安装）"
fi

# 解析实际签名过期时间
EXPIRY_TS=$(python3 -c "
import plistlib, sys
try:
    with open('$APP/embedded.mobileprovision', 'rb') as f:
        content = f.read()
    s = content.find(b'<?xml')
    e = content.find(b'</plist>') + 8
    if s != -1 and e != -1:
        data = plistlib.loads(content[s:e])
        print(int(data['ExpirationDate'].timestamp()))
        sys.exit(0)
except Exception:
    pass
sys.exit(1)
" 2>/dev/null || echo 0)

date +%s > "$BUILD_DIR/.last_renew_timestamp"
if [[ "$EXPIRY_TS" -gt 0 ]]; then
  echo "$EXPIRY_TS" > "$BUILD_DIR/.profile_expiration_timestamp"
  EXPIRY_STR=$(date -r "$EXPIRY_TS" '+%m月%d日 %H:%M')
  echo "✅ 安装完成，签名实际有效期至 $EXPIRY_STR"
else
  echo "✅ 安装完成"
fi

