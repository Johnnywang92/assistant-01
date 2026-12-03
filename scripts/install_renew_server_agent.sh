#!/bin/zsh
# 安装并启动 Mac 端「手机一键触发无线续签」后台常驻服务（LaunchAgent）
# 用法：./scripts/install_renew_server_agent.sh
# 卸载：./scripts/install_renew_server_agent.sh --uninstall
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIG="$ROOT/scripts/config.local"
SERVER_SCRIPT="$ROOT/scripts/renew_server.py"
PLIST_PATH="$HOME/Library/LaunchAgents/com.yifanwang.assistant.renew-server.plist"
LABEL="com.yifanwang.assistant.renew-server"
LOG_OUT="$ROOT/build/renew_server_launchd.out.log"
LOG_ERR="$ROOT/build/renew_server_launchd.err.log"

if [[ "${1:-}" == "--uninstall" ]]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  rm -f "$PLIST_PATH"
  echo "✅ 已卸载无线续签触发服务 ($LABEL)。"
  exit 0
fi

if [[ ! -f "$CONFIG" ]]; then
  echo "❌ 缺少 $CONFIG，请先参考 scripts/config.example 配置 DEVICE_ID 等参数。" >&2
  exit 1
fi

chmod +x "$SERVER_SCRIPT" "$ROOT/scripts/auto_renew.sh"

# 若尚未配置 Token，自动生成 48 位随机十六进制密钥并写入 scripts/config.local
if ! grep -q '^RENEW_SERVER_TOKEN=' "$CONFIG"; then
  TOKEN=$(openssl rand -hex 24)
  {
    echo ""
    echo "# 手机端一键触发无线续签服务鉴权密钥（自动生成，勿提交到 git）"
    echo "RENEW_SERVER_TOKEN=\"$TOKEN\""
    echo "RENEW_SERVER_PORT=\"18765\""
  } >> "$CONFIG"
  echo "🔐 已自动生成 RENEW_SERVER_TOKEN 并写入 scripts/config.local"
fi

source "$CONFIG"
PORT="${RENEW_SERVER_PORT:-18765}"
TOKEN="${RENEW_SERVER_TOKEN:-}"

mkdir -p "$HOME/Library/LaunchAgents" "$ROOT/build"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>${SERVER_SCRIPT}</string>
  </array>
  <key>WorkingDirectory</key>
  <string>${ROOT}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${LOG_OUT}</string>
  <key>StandardErrorPath</key>
  <string>${LOG_ERR}</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH"

LAN_IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo "<Mac局域网IP>")
TS_IP=$(tailscale ip -4 2>/dev/null | head -n 1 || echo "")

echo ""
echo "✅ 手机端无线续签触发服务已启动并设为开机自启！"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [[ -n "$TS_IP" ]]; then
  echo "Tailscale 地址（推荐）：http://${TS_IP}:${PORT}"
fi
echo "局域网地址：           http://${LAN_IP}:${PORT}"
echo "鉴权 Token：           ${TOKEN}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "请在 iPhone「小助 → 设置 → 系统 → 证书签名与无线续签」中填入上方地址与 Token。"
