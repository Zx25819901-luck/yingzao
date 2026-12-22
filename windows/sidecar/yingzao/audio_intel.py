"""AudioIntelligence (Windows) — signal analysis only, no models.

- silence_segments: PCM energy analysis (mirrors the iOS AVAssetReader design).
- highlight_scores: scene cuts (ffmpeg scdet) + audio peaks + optional face
  presence (skipped when no face model is available — score uses the two
  deterministic signals and reports which signals contributed).
"""
from __future__ import annotations

import subprocess

import numpy as np

from .editor import FFMPEG, probe
from .errors import AssetUnreadable

SR = 16000
HOP = 0.05  # 50ms analysis hop


def decode_pcm(path: str) -> np.ndarray:
    """Decode any media file to mono float32 PCM at 16kHz via ffmpeg."""
    proc = subprocess.run(
        [FFMPEG, "-v", "error", "-i", path, "-vn", "-ac", "1", "-ar", str(SR),
         "-f", "f32le", "-"],
        capture_output=True,
    )
    if proc.returncode != 0 or not proc.stdout:
        raise AssetUnreadable(f"cannot decode audio from {path}")
    return np.frombuffer(proc.stdout, dtype=np.float32)


def _frame_db(pcm: np.ndarray) -> tuple[np.ndarray, float]:
    hop = int(SR * HOP)
    n = len(pcm) // hop
    if n == 0:
        return np.array([]), 0.0
    frames = pcm[: n * hop].reshape(n, hop)
    rms = np.sqrt((frames.astype(np.float64) ** 2).mean(axis=1) + 1e-12)
    db = 20 * np.log10(rms + 1e-9)
    return db, n * HOP


def silence_segments(path: str, threshold_db: float = -38.0,
                     min_silence: float = 0.4, keep_padding: float = 0.12) -> dict:
    """Return silent ranges and the complementary keep ranges.

    Ranges are dicts {start, duration} in seconds, matching the Swift
    [TimeRange] shape used by AudioAnalyzer.silenceSegments.
    """
    pcm = decode_pcm(path)
    db, total = _frame_db(pcm)
    if db.size == 0:
        return {"silences": [], "keeps": [], "duration": 0.0}
    silent = db < threshold_db
    ranges: list[tuple[float, float]] = []
    start = None
    for i, s in enumerate(silent):
        if s and start is None:
            start = i * HOP
        elif not s and start is not None:
            end = i * HOP
            if end - start >= min_silence:
                ranges.append((start, end))
            start = None
    if start is not None and total - start >= min_silence:
        ranges.append((start, total))
    silences = [{"start": round(a, 3), "duration": round(b - a, 3)} for a, b in ranges]
    keeps = []
    cursor = 0.0
    for a, b in ranges:
        keep_end = a + keep_padding
        if keep_end > cursor:
            keeps.append({"start": round(cursor, 3), "duration": round(keep_end - cursor, 3)})
        cursor = max(cursor, b - keep_padding)
    if cursor < total:
        keeps.append({"start": round(cursor, 3), "duration": round(total - cursor, 3)})
    keeps = [k for k in keeps if k["duration"] > 0.05]
    return {"silences": silences, "keeps": keeps, "duration": round(total, 3)}


def scene_cuts(path: str, threshold: float = 0.35) -> list[float]:
    """Scene-change timestamps via ffmpeg scdet (metadata printed to stderr)."""
    proc = subprocess.run(
        [FFMPEG, "-hide_banner", "-i", path, "-filter:v",
         f"select='gt(scene,{threshold})',metadata=print", "-f", "null", "-"],
        capture_output=True, text=True,
    )
    cuts = []
    for line in proc.stderr.splitlines():
        # Lines look like: "[Parsed_metadata_1 @ 0x...] frame:0 pts:46080 pts_time:3"
        if "frame:" in line and "pts_time:" in line:
            try:
                cuts.append(float(line.split("pts_time:")[1].split()[0]))
            except (ValueError, IndexError):
                pass
    return cuts


def highlight_scores(path: str, weights: dict | None = None,
                     segment_len: float = 3.0) -> list[dict]:
    """Score fixed windows: scene-cut density + audio peak energy.

    Returns [{start, duration, score, signals}] sorted by score desc.
    Face-presence is part of the iOS design; on Windows it is included only
    when a face model package is installed (not in v1) — the `signals` field
    records exactly which signals contributed, never silently faked.
    """
    weights = weights or {"scene": 0.5, "audio": 0.5, "face": 0.0}
    info = probe(path)
    total = info["duration"] or 0.0
    if total <= 0:
        return []
    cuts = scene_cuts(path)
    pcm = decode_pcm(path) if info["hasAudio"] else np.array([], dtype=np.float32)
    db, _ = _frame_db(pcm) if pcm.size else (np.array([]), 0.0)
    out = []
    n = int(np.ceil(total / segment_len))
    for i in range(n):
        start = i * segment_len
        dur = min(segment_len, total - start)
        scene_hits = sum(1 for c in cuts if start <= c < start + dur)
        scene_score = min(1.0, scene_hits / 2.0)
        if db.size:
            a = int(start / HOP)
            b = min(db.size, int((start + dur) / HOP))
            peak = float(db[a:b].max()) if b > a else -60.0
            audio_score = float(np.clip((peak + 45.0) / 45.0, 0.0, 1.0))
        else:
            audio_score = 0.0
        score = (weights.get("scene", 0.5) * scene_score
                 + weights.get("audio", 0.5) * audio_score
                 + weights.get("face", 0.0) * 0.0)
        out.append({
            "start": round(start, 3),
            "duration": round(dur, 3),
            "score": round(score, 4),
            "signals": {"scene": round(scene_score, 4), "audio": round(audio_score, 4)},
        })
    out.sort(key=lambda s: s["score"], reverse=True)
    return out
