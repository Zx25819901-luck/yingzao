# PyInstaller spec for the YingZao sidecar (Windows packaging).
# Build (on the Windows machine / CI):
#   pyinstaller yingzao-sidecar.spec --distpath dist --workpath build
# Output: dist/yingzao-sidecar.exe — placed next to the Tauri app exe.
#
# SPIKE-REPORT hard notes honored here:
# - faster-whisper must NOT pull a conflicting PyAV: we feed it ffmpeg-decoded
#   float32 arrays, and `av` is excluded from the bundle entirely.
# - CUDA/cuDNN DLLs are NOT bundled; ONNX Runtime falls back CUDA -> DirectML
#   -> CPU per ARCHITECTURE-PC provider chain. Ship the CPU/DirectML wheel.
# - Model files are NOT bundled; they download on first use (model_store).
from PyInstaller.utils.hooks import collect_data_files

datas = []
datas += collect_data_files("ctranslate2")

a = Analysis(
    ["sidecar_main.py"],
    pathex=["."],
    binaries=[],
    datas=datas,
    hiddenimports=["onnxruntime", "faster_whisper", "ctranslate2", "opencc"],
    excludes=["av", "torch", "tensorflow"],
    noarchive=False,
)
pyz = PYZ(a.pure)
exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.datas,
    [],
    name="yingzao-sidecar",
    console=True,  # Tauri parses the stdout readiness line; keep console subsystem
    onefile=True,
)
