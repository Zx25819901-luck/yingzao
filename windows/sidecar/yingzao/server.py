"""Localhost HTTP API for the Tauri shell (ARCHITECTURE-PC.md §2.1).

Stdlib-only (no web framework dependency — keeps the PyInstaller bundle
small). Auth: random per-launch token in the X-YingZao-Token header
(Tauri passes it via the startup handshake; YINGZAO_TOKEN env overrides
for development/testing).
"""
from __future__ import annotations

import json
import os
import secrets
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import __version__
from .errors import YingZaoError

# GenerationProvider placeholders for the AI 連結中心 (ARCHITECTURE.md §4.4).
# 本期只做介面與抽象：不接真 API、不發任何網路生成請求。
PROVIDERS = [
    {"providerID": "openai", "displayName": "OpenAI (GPT)", "kind": "api-key",
     "capabilities": ["videoGeneration", "generativeEdit"], "status": "not-configured"},
    {"providerID": "google-gemini", "displayName": "Google Gemini", "kind": "api-key",
     "capabilities": ["videoGeneration", "motionTransfer", "generativeEdit"],
     "status": "not-configured"},
    {"providerID": "claude-dispatch", "displayName": "Muse 派工", "kind": "dispatch",
     "capabilities": ["videoGeneration", "motionTransfer", "generativeEdit"],
     "status": "not-configured"},
]
_provider_keys: dict[str, str] = {}  # in-memory only, never written to disk


def provider_status() -> list[dict]:
    out = []
    for p in PROVIDERS:
        q = dict(p)
        if p["providerID"] in _provider_keys:
            q["status"] = "configured"
        out.append(q)
    return out


class Context:
    def __init__(self, workspace: str, model_root: str):
        from .model_store import ModelStore

        self.workspace = workspace
        self.models = ModelStore(model_root)
        os.makedirs(workspace, exist_ok=True)
        os.makedirs(os.path.join(workspace, "projects"), exist_ok=True)
        os.makedirs(os.path.join(workspace, "exports"), exist_ok=True)


def make_handler(ctx: Context, token: str):
    from . import audio_intel, editor, project_store, subtitles, templates
    from .model_store import ModelStore  # noqa: F401  (typing aid)

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):  # quiet
            pass

        # -- plumbing -------------------------------------------------
        def _send(self, code: int, payload: dict):
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _body(self) -> dict:
            length = int(self.headers.get("Content-Length") or 0)
            if length == 0:
                return {}
            return json.loads(self.rfile.read(length).decode("utf-8"))

        def _authed(self) -> bool:
            return secrets.compare_digest(self.headers.get("X-YingZao-Token", ""), token)

        # -- routing --------------------------------------------------
        def do_GET(self):
            if self.path == "/health":
                return self._send(200, {"ok": True, "version": __version__})
            if not self._authed():
                return self._send(401, {"error": "unauthorized"})
            try:
                if self.path == "/templates":
                    return self._send(200, {"templates": project_store.list_builtin_templates()})
                if self.path == "/providers":
                    return self._send(200, {"providers": provider_status()})
                if self.path == "/models":
                    pkgs = []
                    for pkg in ctx.models.catalog["packages"]:
                        pkgs.append({
                            "packageID": pkg["packageID"],
                            "version": pkg["version"],
                            "license": pkg["license"],
                            "delivery": pkg["delivery"],
                            "installed": ctx.models.is_installed(pkg["packageID"]),
                        })
                    return self._send(200, {"packages": pkgs})
                if self.path == "/projects":
                    names = sorted(
                        f for f in os.listdir(os.path.join(ctx.workspace, "projects"))
                        if f.endswith(".json")
                    )
                    return self._send(200, {"projects": names})
                return self._send(404, {"error": "not found"})
            except YingZaoError as e:
                return self._send(400, {"error": e.code, "message": str(e)})
            except Exception as e:  # pragma: no cover
                return self._send(500, {"error": "internal", "message": str(e)})

        def do_POST(self):
            if not self._authed():
                return self._send(401, {"error": "unauthorized"})
            try:
                body = self._body()
                route = self.path
                if route == "/projects":
                    proj = project_store.new_project(body.get("title", "未命名專案"),
                                                     body.get("aspect", "9:16"))
                    name = f"{proj['id']}.clipproj.json"
                    project_store.save_project(
                        proj, os.path.join(ctx.workspace, "projects", name))
                    return self._send(200, {"project": proj, "file": name})
                if route == "/projects/save":
                    name = os.path.basename(body["file"])
                    project_store.save_project(
                        body["project"], os.path.join(ctx.workspace, "projects", name))
                    return self._send(200, {"ok": True})
                if route == "/apply-template":
                    template = project_store.load_template(body["templateID"])
                    proj = templates.apply_template(template, body["applyInput"])
                    return self._send(200, {"project": proj})
                if route == "/export":
                    proj = project_store.load_project(
                        os.path.join(ctx.workspace, "projects", os.path.basename(body["file"])))
                    asset_paths = {
                        a["assetID"]: os.path.join(ctx.workspace, a["file"])
                        for a in proj["assets"]
                    }
                    out = os.path.join(ctx.workspace, "exports",
                                       body.get("outputName", "export.mp4"))
                    info = editor.export_project(proj, asset_paths, out,
                                                 preset=body.get("preset", "source"))
                    return self._send(200, {"export": info})
                if route == "/analyze/silence":
                    return self._send(200, audio_intel.silence_segments(
                        body["path"], threshold_db=float(body.get("thresholdDB", -38.0))))
                if route == "/analyze/highlights":
                    return self._send(200, {"segments": audio_intel.highlight_scores(body["path"])})
                if route == "/subtitles":
                    cues = subtitles.transcribe(
                        body["path"], model_size=body.get("modelSize", "small"),
                        model_dir=body.get("modelDir"))
                    return self._send(200, {"cues": cues, "srt": subtitles.cues_to_srt(cues)})
                if route == "/models/install":
                    path = ctx.models.install(body["packageID"])
                    return self._send(200, {"installed": path})
                if route.startswith("/providers/") and route.endswith("/key"):
                    pid = route.split("/")[2]
                    if pid not in {p["providerID"] for p in PROVIDERS}:
                        return self._send(404, {"error": "unknown provider"})
                    if body.get("apiKey"):
                        _provider_keys[pid] = body["apiKey"]
                    return self._send(200, {"providers": provider_status()})
                return self._send(404, {"error": "not found"})
            except YingZaoError as e:
                return self._send(400, {"error": e.code, "message": str(e)})
            except KeyError as e:
                return self._send(400, {"error": "badRequest", "message": f"missing field {e}"})
            except Exception as e:  # pragma: no cover
                return self._send(500, {"error": "internal", "message": str(e)})

    return Handler


def serve(port: int = 0, workspace: str | None = None, model_root: str | None = None,
          token: str | None = None) -> ThreadingHTTPServer:
    workspace = workspace or os.path.join(os.path.expanduser("~"), "YingZao")
    model_root = model_root or os.path.join(workspace, "models")
    token = token or os.environ.get("YINGZAO_TOKEN") or secrets.token_hex(16)
    ctx = Context(workspace, model_root)
    server = ThreadingHTTPServer(("127.0.0.1", port), make_handler(ctx, token))
    server.yingzao_token = token  # type: ignore[attr-defined]
    return server


if __name__ == "__main__":
    import sys

    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    srv = serve(port=port)
    print(f"YingZao sidecar on 127.0.0.1:{srv.server_address[1]} token={srv.yingzao_token}")
    srv.serve_forever()
