#!/usr/bin/env python3
import argparse
import json
import subprocess
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from threading import Lock
from time import sleep, time
from urllib.parse import parse_qs, unquote, urlparse


def is_allowed_url(raw: str) -> bool:
    try:
        p = urlparse(raw)
    except Exception:
        return False
    return p.scheme in ("http", "https") and bool(p.netloc)


def open_in_chrome_app(url: str) -> bool:
    chrome_bin = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    app_user_data_dir = Path.home() / "Library" / "Application Support" / "gitlab-focus-panel" / "chrome-app-profile"
    try:
        app_user_data_dir.mkdir(parents=True, exist_ok=True)
        # Keep only --app + --window-size. --new-window can force regular tabbed window on some builds.
        if chrome_bin.exists():
            subprocess.Popen(
                [
                    str(chrome_bin),
                    f"--user-data-dir={app_user_data_dir}",
                    "--profile-directory=Default",
                    "--no-first-run",
                    "--no-default-browser-check",
                    f"--app={url}",
                    "--window-size=400,500",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        else:
            subprocess.Popen(
                [
                    "open",
                    "-na",
                    "Google Chrome",
                    "--args",
                    f"--user-data-dir={app_user_data_dir}",
                    "--profile-directory=Default",
                    "--no-first-run",
                    "--no-default-browser-check",
                    f"--app={url}",
                    "--window-size=400,500",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        # Chrome on macOS may ignore --window-size in app mode.
        # Force bounds for the window whose active tab URL matches the opened issue URL.
        target_url = url.replace("\\", "\\\\").replace('"', '\\"')
        sleep(0.35)
        subprocess.run(
            [
                "osascript",
                "-e",
                (
                    'tell application "Google Chrome"\n'
                    "activate\n"
                    f'set targetUrl to "{target_url}"\n'
                    "set matchedWindow to missing value\n"
                    "repeat with w in windows\n"
                    "try\n"
                    "if (URL of active tab of w) starts with targetUrl then\n"
                    "set matchedWindow to w\n"
                    "exit repeat\n"
                    "end if\n"
                    "end try\n"
                    "end repeat\n"
                    "if matchedWindow is missing value then\n"
                    "if (count of windows) > 0 then set matchedWindow to front window\n"
                    "end if\n"
                    "if matchedWindow is not missing value then\n"
                    "set winW to 400\n"
                    "set winH to 500\n"
                    "set leftPos to 1290\n"
                    "set topPos to 40\n"
                    "set bounds of matchedWindow to {leftPos, topPos, leftPos + winW, topPos + winH}\n"
                    "set index of matchedWindow to 1\n"
                    "end if\n"
                    "end tell"
                ),
            ],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=4,
        )
        return True
    except Exception:
        return False


class Handler(BaseHTTPRequestHandler):
    runtime_dir: Path = Path(".")
    base_dir: Path = Path(".")
    update_script: Path = Path("")
    collect_script: Path = Path("")
    pipeline_script: Path = Path("")
    suggestions_pipeline_script: Path = Path("")
    config_path: Path = Path("")
    self_base_url: str = "http://127.0.0.1:58119"
    refresh_lock = Lock()
    last_refresh_at = 0.0

    def _send_json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_html(self, code: int, body: bytes) -> None:
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        p = urlparse(self.path)
        if p.path == "/health":
            self._send_json(200, {"ok": True})
            return

        if p.path == "/open":
            q = parse_qs(p.query)
            target = unquote((q.get("url") or [""])[0]).strip()
            if not target or not is_allowed_url(target):
                self._send_json(400, {"ok": False, "error": "invalid_url"})
                return
            ok = open_in_chrome_app(target)
            if ok:
                self._send_json(200, {"ok": True})
            else:
                self._send_json(500, {"ok": False, "error": "open_failed"})
            return

        if p.path == "/refresh":
            now = time()
            # Protect from accidental rapid-fire refreshes from repeated hover events.
            if now - self.last_refresh_at < 1.0:
                self._send_json(200, {"ok": True, "throttled": True})
                return
            with self.refresh_lock:
                Handler.last_refresh_at = now
                try:
                    subprocess.run(
                        [str(self.update_script), str(self.config_path)],
                        check=False,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        timeout=20,
                    )
                    self._send_json(200, {"ok": True})
                except Exception:
                    self._send_json(500, {"ok": False, "error": "refresh_failed"})
            return

        if p.path == "/prepare-standup":
            q = parse_qs(p.query)
            days_raw = (q.get("days") or ["1"])[0].strip()
            try:
                days = int(days_raw)
            except Exception:
                self._send_json(400, {"ok": False, "error": "invalid_days"})
                return
            if days < 1 or days > 30:
                self._send_json(400, {"ok": False, "error": "days_out_of_range"})
                return
            lookback_hours = str(days * 24)
            with self.refresh_lock:
                try:
                    if not self.collect_script or not self.collect_script.exists():
                        self._send_json(500, {"ok": False, "error": "collect_script_missing"})
                        return
                    proc = subprocess.run(
                        [str(self.collect_script), str(self.config_path), lookback_hours],
                        check=False,
                        capture_output=True,
                        text=True,
                        timeout=180,
                    )
                    if proc.returncode != 0:
                        self._send_json(
                            500,
                            {
                                "ok": False,
                                "error": "prepare_failed",
                                "stderr": (proc.stderr or "").strip()[:500],
                            },
                        )
                        return
                    context_md = ""
                    for line in (proc.stdout or "").splitlines():
                        if line.startswith("context_md="):
                            context_md = line.split("=", 1)[1].strip()
                            break
                    self._send_json(200, {"ok": True, "days": days, "context_md": context_md})
                except Exception:
                    self._send_json(500, {"ok": False, "error": "prepare_failed"})
            return

        if p.path == "/run-standup":
            q = parse_qs(p.query)
            days_raw = (q.get("days") or ["1"])[0].strip()
            try:
                days = int(days_raw)
            except Exception:
                self._send_json(400, {"ok": False, "error": "invalid_days"})
                return
            if days < 1 or days > 30:
                self._send_json(400, {"ok": False, "error": "days_out_of_range"})
                return
            with self.refresh_lock:
                try:
                    if not self.pipeline_script or not self.pipeline_script.exists():
                        self._send_json(500, {"ok": False, "error": "pipeline_script_missing"})
                        return
                    proc = subprocess.run(
                        [str(self.pipeline_script), str(self.config_path), str(days)],
                        check=False,
                        capture_output=True,
                        text=True,
                        timeout=300,
                    )
                    if proc.returncode != 0:
                        self._send_json(
                            500,
                            {
                                "ok": False,
                                "error": "run_failed",
                                "stderr": (proc.stderr or "").strip()[:700],
                            },
                        )
                        return
                    context_md = ""
                    reply_json = ""
                    raw_json = ""
                    for line in (proc.stdout or "").splitlines():
                        if line.startswith("context_md="):
                            context_md = line.split("=", 1)[1].strip()
                        elif line.startswith("reply_json="):
                            reply_json = line.split("=", 1)[1].strip()
                        elif line.startswith("raw_json="):
                            raw_json = line.split("=", 1)[1].strip()
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "days": days,
                            "context_md": context_md,
                            "reply_json": reply_json,
                            "raw_json": raw_json,
                        },
                    )
                except Exception:
                    self._send_json(500, {"ok": False, "error": "run_failed"})
            return

        if p.path == "/run-suggestions":
            q = parse_qs(p.query)
            n_raw = (q.get("n") or ["5"])[0].strip()
            run_arg = n_raw
            if run_arg not in ("all", "*"):
                try:
                    n_value = int(run_arg)
                except Exception:
                    self._send_json(400, {"ok": False, "error": "invalid_n"})
                    return
                if n_value < 1 or n_value > 100:
                    self._send_json(400, {"ok": False, "error": "n_out_of_range"})
                    return
                run_arg = str(n_value)
            with self.refresh_lock:
                try:
                    if not self.suggestions_pipeline_script or not self.suggestions_pipeline_script.exists():
                        self._send_json(500, {"ok": False, "error": "suggestions_pipeline_script_missing"})
                        return
                    proc = subprocess.run(
                        [str(self.suggestions_pipeline_script), str(self.config_path), run_arg],
                        check=False,
                        capture_output=True,
                        text=True,
                        timeout=300,
                    )
                    if proc.returncode != 0:
                        self._send_json(
                            500,
                            {
                                "ok": False,
                                "error": "run_suggestions_failed",
                                "stderr": (proc.stderr or "").strip()[:700],
                            },
                        )
                        return
                    context_md = ""
                    reply_json = ""
                    raw_json = ""
                    for line in (proc.stdout or "").splitlines():
                        if line.startswith("context_md="):
                            context_md = line.split("=", 1)[1].strip()
                        elif line.startswith("reply_json="):
                            reply_json = line.split("=", 1)[1].strip()
                        elif line.startswith("raw_json="):
                            raw_json = line.split("=", 1)[1].strip()
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "n_requested": run_arg,
                            "context_md": context_md,
                            "reply_json": reply_json,
                            "raw_json": raw_json,
                        },
                    )
                except Exception:
                    self._send_json(500, {"ok": False, "error": "run_suggestions_failed"})
            return

        if p.path == "/open-standup":
            try:
                target = f"{self.self_base_url.rstrip('/')}/standup"
                subprocess.run(
                    ["open", target],
                    check=False,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=5,
                )
                self._send_json(200, {"ok": True, "url": target})
            except Exception:
                self._send_json(500, {"ok": False, "error": "open_failed"})
            return

        if p.path == "/open-suggestions":
            try:
                target = f"{self.self_base_url.rstrip('/')}/standup?tab=suggestions"
                subprocess.run(
                    ["open", target],
                    check=False,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=5,
                )
                self._send_json(200, {"ok": True, "url": target})
            except Exception:
                self._send_json(500, {"ok": False, "error": "open_failed"})
            return

        if p.path in ("/standup", "/standup.html"):
            page = self.base_dir / "standup_viewer.html"
            if not page.exists():
                self._send_html(404, b"<h1>standup_viewer.html not found</h1>")
                return
            self._send_html(200, page.read_bytes())
            return

        if p.path == "/api/standup/replies":
            replies_dir = self.base_dir / "standup-local" / "replies"
            if not replies_dir.exists():
                self._send_json(200, {"ok": True, "files": []})
                return
            files = []
            for item in replies_dir.glob("reply_*.json"):
                if not item.is_file():
                    continue
                stat = item.stat()
                files.append(
                    {
                        "name": item.name,
                        "mtime": int(stat.st_mtime),
                        "size": int(stat.st_size),
                    }
                )
            files.sort(key=lambda x: x["mtime"], reverse=True)
            self._send_json(200, {"ok": True, "files": files})
            return

        if p.path == "/api/suggestions/replies":
            replies_dir = self.base_dir / "sources" / "suggestions" / "replies"
            if not replies_dir.exists():
                self._send_json(200, {"ok": True, "files": []})
                return
            files = []
            for item in replies_dir.glob("reply_*.json"):
                if not item.is_file():
                    continue
                stat = item.stat()
                files.append(
                    {
                        "name": item.name,
                        "mtime": int(stat.st_mtime),
                        "size": int(stat.st_size),
                    }
                )
            files.sort(key=lambda x: x["mtime"], reverse=True)
            self._send_json(200, {"ok": True, "files": files})
            return

        if p.path == "/api/standup/reply":
            q = parse_qs(p.query)
            name = (q.get("file") or [""])[0].strip()
            if not name or "/" in name or "\\" in name or not name.endswith(".json"):
                self._send_json(400, {"ok": False, "error": "invalid_file"})
                return
            if not name.startswith("reply_"):
                self._send_json(400, {"ok": False, "error": "unsupported_file"})
                return
            target = (self.base_dir / "standup-local" / "replies" / name).resolve()
            allowed = (self.base_dir / "standup-local" / "replies").resolve()
            if allowed not in target.parents:
                self._send_json(403, {"ok": False, "error": "forbidden"})
                return
            if not target.exists() or not target.is_file():
                self._send_json(404, {"ok": False, "error": "not_found"})
                return
            try:
                data = json.loads(target.read_text(encoding="utf-8"))
            except Exception:
                self._send_json(500, {"ok": False, "error": "invalid_json"})
                return
            self._send_json(200, {"ok": True, "file": name, "data": data})
            return

        if p.path == "/api/suggestions/reply":
            q = parse_qs(p.query)
            name = (q.get("file") or [""])[0].strip()
            if not name or "/" in name or "\\" in name or not name.endswith(".json"):
                self._send_json(400, {"ok": False, "error": "invalid_file"})
                return
            if not name.startswith("reply_"):
                self._send_json(400, {"ok": False, "error": "unsupported_file"})
                return
            target = (self.base_dir / "sources" / "suggestions" / "replies" / name).resolve()
            allowed = (self.base_dir / "sources" / "suggestions" / "replies").resolve()
            if allowed not in target.parents:
                self._send_json(403, {"ok": False, "error": "forbidden"})
                return
            if not target.exists() or not target.is_file():
                self._send_json(404, {"ok": False, "error": "not_found"})
                return
            try:
                data = json.loads(target.read_text(encoding="utf-8"))
            except Exception:
                self._send_json(500, {"ok": False, "error": "invalid_json"})
                return
            self._send_json(200, {"ok": True, "file": name, "data": data})
            return

        if p.path in ("/", "/panel.html"):
            panel = self.runtime_dir / "panel.html"
            if not panel.exists():
                self._send_html(404, b"<h1>panel.html not found</h1>")
                return
            self._send_html(200, panel.read_bytes())
            return

        self._send_json(404, {"ok": False, "error": "not_found"})

    def log_message(self, fmt: str, *args) -> None:
        return


class ReusableHTTPServer(HTTPServer):
    allow_reuse_address = True


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--runtime-dir", type=str, required=True)
    parser.add_argument("--update-script", type=str, required=True)
    parser.add_argument("--collect-script", type=str, required=False, default="")
    parser.add_argument("--pipeline-script", type=str, required=False, default="")
    parser.add_argument("--suggestions-pipeline-script", type=str, required=False, default="")
    parser.add_argument("--config-path", type=str, required=True)
    parser.add_argument("--self-base-url", type=str, required=False, default="")
    args = parser.parse_args()

    Handler.runtime_dir = Path(args.runtime_dir)
    Handler.base_dir = Handler.runtime_dir.resolve().parent
    Handler.update_script = Path(args.update_script)
    Handler.collect_script = Path(args.collect_script) if args.collect_script else Path("")
    Handler.pipeline_script = Path(args.pipeline_script) if args.pipeline_script else Path("")
    Handler.suggestions_pipeline_script = (
        Path(args.suggestions_pipeline_script) if args.suggestions_pipeline_script else Path("")
    )
    Handler.config_path = Path(args.config_path)
    if args.self_base_url:
        Handler.self_base_url = args.self_base_url
    server = ReusableHTTPServer(("127.0.0.1", args.port), Handler)
    server.serve_forever()


if __name__ == "__main__":
    main()
