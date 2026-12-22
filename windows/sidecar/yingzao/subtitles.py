"""Speech recognition (Windows) — faster-whisper + OpenCC s2tw.

Hard rules from SPIKE-REPORT.md:
- faster-whisper is fed a decoded float32 numpy array (PyAV version drift
  makes its internal file decoding unreliable; we decode via ffmpeg).
- Whisper emits Simplified Chinese for zh; every cue passes OpenCC s2tw
  before it is stored or exported. This is a pipeline step, not an option.
"""
from __future__ import annotations

import os
import threading

from .audio_intel import decode_pcm
from .errors import AssetUnreadable

_MODEL_CACHE: dict[str, object] = {}
_LOCK = threading.Lock()
_cc = None


def _converter():
    global _cc
    if _cc is None:
        from opencc import OpenCC

        _cc = OpenCC("s2tw")
    return _cc


def to_traditional(text: str) -> str:
    return _converter().convert(text)


def _model(model_size: str, model_dir: str | None):
    key = f"{model_size}:{model_dir}"
    with _LOCK:
        if key not in _MODEL_CACHE:
            from faster_whisper import WhisperModel

            source = model_dir or model_size
            device = "cpu"
            compute = "int8"
            try:
                import ctranslate2

                if "cuda" in ctranslate2.get_supported_compute_types("cuda"):
                    device, compute = "cuda", "float16"
            except Exception:
                pass
            _MODEL_CACHE[key] = WhisperModel(source, device=device, compute_type=compute)
        return _MODEL_CACHE[key]


def transcribe(path: str, model_size: str = "small", language: str | None = "zh",
               model_dir: str | None = None) -> list[dict]:
    """Transcribe media file -> [{start, end, text}] with Traditional Chinese."""
    if not os.path.exists(path):
        raise AssetUnreadable(f"media missing: {path}")
    pcm = decode_pcm(path)
    model = _model(model_size, model_dir)
    segments, info = model.transcribe(
        pcm, language=language, beam_size=5, vad_filter=True
    )
    cues = []
    for seg in segments:
        text = to_traditional(seg.text.strip())
        if text:
            cues.append(
                {"start": round(float(seg.start), 3),
                 "end": round(float(seg.end), 3),
                 "text": text}
            )
    return cues


def _srt_time(seconds: float) -> str:
    ms = int(round(seconds * 1000))
    h, rem = divmod(ms, 3600000)
    m, rem = divmod(rem, 60000)
    s, ms = divmod(rem, 1000)
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def cues_to_srt(cues: list[dict]) -> str:
    lines = []
    for i, cue in enumerate(cues, 1):
        lines.append(str(i))
        lines.append(f"{_srt_time(cue['start'])} --> {_srt_time(cue['end'])}")
        lines.append(cue["text"])
        lines.append("")
    return "\n".join(lines)
