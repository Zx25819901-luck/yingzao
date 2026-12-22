"""PyInstaller entry point for the YingZao sidecar.

Usage: yingzao-sidecar.exe [port]   (port 0 = auto-assign)
Prints one readiness line on stdout for the Tauri shell to parse:
    YingZao sidecar on 127.0.0.1:<port> token=<hex>
Workspace/model roots default to %LOCALAPPDATA%/YingZao (override with
YINGZAO_WORKSPACE / YINGZAO_MODELS env vars).
"""
import os
import sys

from yingzao.server import serve


def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")
    root = os.path.join(base, "YingZao")
    workspace = os.environ.get("YINGZAO_WORKSPACE") or os.path.join(root, "Projects")
    models = os.environ.get("YINGZAO_MODELS") or os.path.join(root, "Models")
    server = serve(port=port, workspace=workspace, model_root=models)
    print(f"YingZao sidecar on 127.0.0.1:{server.server_address[1]} "
          f"token={server.yingzao_token}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
