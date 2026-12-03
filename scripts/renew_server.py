#!/usr/bin/env python3
"""
Mac 端轻量级无线续签触发服务（零第三方依赖，仅使用 Python 标准库）。

配合 iPhone「小助 → 设置 → 系统 → App 无线续签」使用：
- GET  /health  存活探测
- GET  /status  查询当前续签状态与最近日志（需要 Bearer Token）
- POST /renew   后台触发 scripts/auto_renew.sh --force（需要 Bearer Token）

配置项读取自 scripts/config.local（或同名环境变量）：
- RENEW_SERVER_TOKEN  鉴权密钥（必填，未配置时拒绝启动）
- RENEW_SERVER_PORT   监听端口（默认 18765）
- RENEW_SERVER_BIND   绑定地址（默认 0.0.0.0，同时支持局域网与 Tailscale）
"""

from __future__ import annotations

import hmac
import json
import os
import plistlib
import socket
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONFIG_PATH = ROOT / "scripts" / "config.local"
RENEW_SCRIPT = ROOT / "scripts" / "auto_renew.sh"
BUILD_DIR = ROOT / "build"
LOG_PATH = BUILD_DIR / "renew_server.log"
PROVISION_PATH = BUILD_DIR / "Build" / "Products" / "Release-iphoneos" / "Assistant.app" / "embedded.mobileprovision"


def load_config() -> dict[str, str]:
    cfg: dict[str, str] = {}
    if CONFIG_PATH.exists():
        for raw_line in CONFIG_PATH.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
                val = val[1:-1]
            cfg[key] = val
    for env_key in ("RENEW_SERVER_TOKEN", "RENEW_SERVER_PORT", "RENEW_SERVER_BIND"):
        if env_key in os.environ and os.environ[env_key].strip():
            cfg[env_key] = os.environ[env_key].strip()
    return cfg


def iso_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def read_profile_expiry_iso() -> str | None:
    if not PROVISION_PATH.exists():
        return None
    try:
        content = PROVISION_PATH.read_bytes()
        start = content.find(b"<?xml")
        end = content.find(b"</plist>")
        if start == -1 or end == -1:
            return None
        data = plistlib.loads(content[start : end + len(b"</plist>")])
        expiry = data.get("ExpirationDate")
        if isinstance(expiry, datetime):
            if expiry.tzinfo is None:
                expiry = expiry.replace(tzinfo=timezone.utc)
            return expiry.astimezone(timezone.utc).isoformat()
    except Exception:
        return None
    return None


def read_log_tail(max_lines: int = 40) -> str:
    if not LOG_PATH.exists():
        return ""
    try:
        lines = LOG_PATH.read_text(encoding="utf-8", errors="replace").splitlines()
        return "\n".join(lines[-max_lines:])
    except Exception:
        return ""


class RenewCoordinator:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.state: str = "idle"  # idle | running | succeeded | failed
        self.started_at: str | None = None
        self.finished_at: str | None = None
        self.exit_code: int | None = None
        self.message: str = "就绪"

    def snapshot(self) -> dict:
        with self._lock:
            return {
                "state": self.state,
                "running": self.state == "running",
                "startedAt": self.started_at,
                "finishedAt": self.finished_at,
                "exitCode": self.exit_code,
                "message": self.message,
                "host": socket.gethostname(),
                "profileExpiryISO": read_profile_expiry_iso(),
                "logTail": read_log_tail(40),
            }

    def trigger(self) -> tuple[bool, dict]:
        with self._lock:
            if self.state == "running":
                return False, {
                    "accepted": False,
                    "state": self.state,
                    "message": "已有续签任务正在执行中，请稍候…",
                }
            self.state = "running"
            self.started_at = iso_now()
            self.finished_at = None
            self.exit_code = None
            self.message = "正在执行无线重签与安装…"

        thread = threading.Thread(target=self._run_worker, daemon=True)
        thread.start()
        return True, {
            "accepted": True,
            "state": "running",
            "message": "已开始无线续签，约需 30~90 秒，请保持手机与 Mac 在同一 Wi-Fi 下。",
        }

    def _run_worker(self) -> None:
        BUILD_DIR.mkdir(parents=True, exist_ok=True)
        header = f"\n===== [{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] 收到手机端远程续签请求 =====\n"
        try:
            with LOG_PATH.open("a", encoding="utf-8") as log_file:
                log_file.write(header)
                log_file.flush()
                proc = subprocess.Popen(
                    ["/bin/zsh", str(RENEW_SCRIPT), "--force"],
                    cwd=str(ROOT),
                    stdout=log_file,
                    stderr=subprocess.STDOUT,
                    env={
                        **os.environ,
                        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + os.environ.get("PATH", ""),
                    },
                )
                code = proc.wait()
        except Exception as exc:
            code = -1
            with LOG_PATH.open("a", encoding="utf-8") as log_file:
                log_file.write(f"[ERROR] 启动续签脚本失败: {exc}\n")

        tail = read_log_tail(15)
        with self._lock:
            self.finished_at = iso_now()
            self.exit_code = code
            if code == 0:
                if "当前未连接或不在同一 Wi-Fi" in tail:
                    self.state = "failed"
                    self.message = "未检测到 iPhone 在同一局域网 Wi-Fi 或 USB 下，回家连上 Wi-Fi 后重试。"
                else:
                    self.state = "succeeded"
                    self.message = "无线续签已完成（有效期 7 天）"
            else:
                self.state = "failed"
                self.message = f"续签失败（退出码 {code}），请查看下方日志。"


def make_handler(expected_token: str, coordinator: RenewCoordinator):
    class RenewRequestHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:
            # 保持 stderr 简洁
            sys.stderr.write(f"[{datetime.now().strftime('%H:%M:%S')}] {self.address_string()} {format % args}\n")

        def _send_json(self, status: int, payload: dict) -> None:
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _is_authorized(self) -> bool:
            auth = self.headers.get("Authorization", "")
            if not auth.startswith("Bearer "):
                return False
            provided = auth[len("Bearer ") :].strip()
            return bool(provided) and hmac.compare_digest(provided, expected_token)

        def do_GET(self) -> None:
            if self.path == "/health":
                self._send_json(HTTPStatus.OK, {"ok": True, "host": socket.gethostname()})
                return
            if self.path == "/status":
                if not self._is_authorized():
                    self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "鉴权失败，请核对 Token"})
                    return
                self._send_json(HTTPStatus.OK, coordinator.snapshot())
                return
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not Found"})

        def do_POST(self) -> None:
            if self.path == "/renew":
                if not self._is_authorized():
                    self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "鉴权失败，请核对 Token"})
                    return
                accepted, payload = coordinator.trigger()
                status = HTTPStatus.ACCEPTED if accepted else HTTPStatus.CONFLICT
                self._send_json(status, payload)
                return
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not Found"})

    return RenewRequestHandler


def main() -> int:
    cfg = load_config()
    token = cfg.get("RENEW_SERVER_TOKEN", "").strip()
    if not token:
        sys.stderr.write("❌ 未在 scripts/config.local 中配置 RENEW_SERVER_TOKEN，请先运行 scripts/install_renew_server_agent.sh。\n")
        return 1

    port = int(cfg.get("RENEW_SERVER_PORT", "18765"))
    bind = cfg.get("RENEW_SERVER_BIND", "0.0.0.0")
    coordinator = RenewCoordinator()
    server = ThreadingHTTPServer((bind, port), make_handler(token, coordinator))
    sys.stderr.write(f"✅ [renew_server] 已启动监听 http://{bind}:{port} (root={ROOT})\n")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
