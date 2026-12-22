"""EditorModule (Windows) — compiles a ProjectFile into FFmpeg calls.

Pipeline (ARCHITECTURE-PC.md §2.3, spike 5 proven):
1. Normalize every clip into a uniform intermediate segment (canvas size/fps,
   H.264 + AAC, photos become Ken Burns or static segments, silent audio is
   synthesized for photo/muted segments).
2. Join segments: concat demuxer when no transitions, xfade/acrossfade chain
   when crossDissolve transitions are present.
3. Mix BGM tracks (volume, fade out; duckUnderVoice lowers BGM gain — the
   sidechain compressor refinement is deferred, see BUILD-LOG).
4. Burn subtitles (SRT via libass `subtitles` filter) when requested.
5. Encode with h264_nvenc when available, else libx264.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile

from .errors import AssetUnreadable, ExportFailed
from .photo import vf_for_chain
from .project_store import project_duration

FFMPEG = shutil.which("ffmpeg") or "ffmpeg"
FFPROBE = shutil.which("ffprobe") or "ffprobe"

PRESETS = {
    "vertical916": (1080, 1920),
    "landscape169": (1920, 1080),
    "square11": (1080, 1080),
    "source": None,
}


def _run(cmd: list[str]) -> subprocess.CompletedProcess:
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise ExportFailed(
            f"command failed ({proc.returncode}): {' '.join(cmd[:6])}...\n{proc.stderr[-2000:]}"
        )
    return proc


def probe(path: str) -> dict:
    if not os.path.exists(path):
        raise AssetUnreadable(f"asset file missing: {path}")
    proc = subprocess.run(
        [FFPROBE, "-v", "error", "-show_streams", "-show_format", "-of", "json", path],
        capture_output=True, text=True,
    )
    if proc.returncode != 0:
        raise AssetUnreadable(f"ffprobe failed for {path}: {proc.stderr[-500:]}")
    info = json.loads(proc.stdout)
    streams = info.get("streams", [])
    video = next((s for s in streams if s.get("codec_type") == "video"), None)
    audio = next((s for s in streams if s.get("codec_type") == "audio"), None)
    duration = None
    if info.get("format", {}).get("duration"):
        duration = float(info["format"]["duration"])
    elif video and video.get("duration"):
        duration = float(video["duration"])
    return {
        "duration": duration,
        "width": int(video["width"]) if video else None,
        "height": int(video["height"]) if video else None,
        "hasAudio": audio is not None,
        "hasVideo": video is not None,
    }


_NVENC_CACHE: bool | None = None


def _nvenc_available() -> bool:
    """Probe with a real 1-frame encode — an ffmpeg build can list h264_nvenc
    while libcuda is absent (seen on this VM), so listing is not proof."""
    global _NVENC_CACHE
    if _NVENC_CACHE is not None:
        return _NVENC_CACHE
    proc = subprocess.run(
        [FFMPEG, "-v", "error", "-f", "lavfi", "-i", "color=size=128x128:duration=0.1",
         "-c:v", "h264_nvenc", "-f", "null", "-"],
        capture_output=True, text=True,
    )
    _NVENC_CACHE = proc.returncode == 0
    return _NVENC_CACHE


def _atempo_chain(speed: float) -> str:
    parts = []
    s = speed
    while s > 2.0:
        parts.append("atempo=2.0")
        s /= 2.0
    while s < 0.5:
        parts.append("atempo=0.5")
        s /= 0.5
    parts.append(f"atempo={s:.4f}")
    return ",".join(parts)


def _kenburns_vf(effect: dict, duration: float, fps: int, w: int, h: int) -> str:
    from_scale = float(effect.get("fromScale", 1.0))
    to_scale = float(effect.get("toScale", 1.1))
    anchor = effect.get("anchor", "center")
    frames = max(1, int(round(duration * fps)))
    # Pre-scale to 2x canvas so zoompan has pixels to work with.
    base = f"scale={w * 2}:{h * 2}:force_original_aspect_ratio=increase,crop={w * 2}:{h * 2}"
    if frames <= 1 or from_scale == to_scale:
        z = f"{from_scale:.4f}"
    else:
        z = f"{from_scale:.4f}+({to_scale:.4f}-{from_scale:.4f})*on/{frames - 1}"
    if anchor == "top":
        x, y = "iw/2-(iw/zoom/2)", "0"
    elif anchor == "bottom":
        x, y = "iw/2-(iw/zoom/2)", "ih-(ih/zoom)"
    else:
        x, y = "iw/2-(iw/zoom/2)", "ih/2-(ih/zoom/2)"
    return f"{base},zoompan=z='{z}':x='{x}':y='{y}':d={frames}:s={w}x{h}:fps={fps}"


def _segment_command(clip: dict, asset: dict, src_path: str, out_path: str,
                     canvas: dict, workdir: str) -> list[str]:
    fps = int(canvas.get("fps", 30))
    w, h = int(canvas["width"]), int(canvas["height"])
    duration = float(clip.get("duration") or 0)
    speed = float(clip.get("speed", 1.0))
    volume = float(clip.get("volume", 1.0))
    effects = clip.get("effects", [])
    info = probe(src_path) if asset["type"] == "video" else {"hasAudio": False}

    cmd = [FFMPEG, "-y", "-v", "error"]
    if asset["type"] == "photo":
        cmd += ["-loop", "1", "-framerate", str(fps), "-t", f"{duration:.3f}", "-i", src_path]
    else:
        rng = clip.get("sourceRange") or {}
        start = float(rng.get("start", 0.0))
        if duration <= 0:
            duration = float(rng.get("duration") or (info["duration"] or 0) - start)
        cmd += ["-ss", f"{start:.3f}", "-t", f"{duration:.3f}", "-i", src_path]
    silent = asset["type"] == "photo" or not info.get("hasAudio") or volume == 0
    if silent:
        cmd += ["-f", "lavfi", "-t", f"{duration / speed:.3f}", "-i",
                "anullsrc=channel_layout=stereo:sample_rate=44100"]

    vf_parts: list[str] = []
    kb = next((e for e in effects if e.get("type") == "kenburns"), None)
    if asset["type"] == "photo" and kb:
        vf_parts.append(_kenburns_vf(kb, duration, fps, w, h))
    else:
        vf_parts.append(
            f"scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},fps={fps}"
        )
    chain = []
    for e in effects:
        if e.get("type") == "filter":
            chain.extend(e.get("chain", []))
    vf = vf_for_chain(chain)
    if vf:
        vf_parts.append(vf)
    if speed != 1.0:
        vf_parts.append(f"setpts=PTS/{speed:.4f}")
    vf_parts.append("format=yuv420p,settb=AVTB")
    cmd += ["-vf", ",".join(vf_parts)]

    af_parts = []
    if speed != 1.0:
        af_parts.append(_atempo_chain(speed))
    if volume != 1.0 and not silent:
        af_parts.append(f"volume={volume:.3f}")
    af_parts.append("aresample=44100")
    cmd += ["-af", ",".join(af_parts)]
    audio_map = "1:a" if silent else "0:a"
    cmd += ["-map", "0:v", "-map", audio_map,
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
            "-c:a", "aac", "-b:a", "160k", "-shortest", out_path]
    return cmd


def _transition_of(clip: dict) -> float:
    for e in clip.get("effects", []):
        if e.get("type") == "transition" and e.get("name") == "crossDissolve":
            return float(e.get("duration", 0.3))
    return 0.0


def export_project(project: dict, asset_paths: dict[str, str], out_path: str,
                   preset: str = "source", burn_subtitles: bool | None = None,
                   workdir: str | None = None) -> dict:
    """Compile + export. Returns probe info of the output file."""
    assets = {a["assetID"]: a for a in project.get("assets", [])}
    clips = project.get("clips", [])
    if not clips:
        raise ExportFailed("project has no clips")
    canvas = dict(project["canvas"])
    if preset != "source" and PRESETS.get(preset):
        canvas["width"], canvas["height"] = PRESETS[preset]
    elif preset == "source":
        first = assets[clips[0]["source"]["assetID"]]
        if first["type"] == "video":
            info = probe(asset_paths[first["assetID"]])
            if info["width"]:
                canvas["width"], canvas["height"] = info["width"], info["height"]

    own_workdir = workdir is None
    workdir = workdir or tempfile.mkdtemp(prefix="yingzao-export-")
    try:
        segments = []
        durations = []
        for i, clip in enumerate(clips):
            asset = assets[clip["source"]["assetID"]]
            seg = os.path.join(workdir, f"seg-{i:03d}.mp4")
            _run(_segment_command(clip, asset, asset_paths[asset["assetID"]], seg, canvas, workdir))
            segments.append(seg)
            durations.append(probe(seg)["duration"])

        transitions = [_transition_of(c) for c in clips]
        has_transitions = any(d > 0 for d in transitions[1:])
        joined = os.path.join(workdir, "joined.mp4")
        if not has_transitions:
            listfile = os.path.join(workdir, "concat.txt")
            with open(listfile, "w", encoding="utf-8") as f:
                for seg in segments:
                    f.write(f"file '{seg}'\n")
            _run([FFMPEG, "-y", "-v", "error", "-f", "concat", "-safe", "0",
                  "-i", listfile, "-c", "copy", joined])
        else:
            cmd = [FFMPEG, "-y", "-v", "error"]
            for seg in segments:
                cmd += ["-i", seg]
            fc = []
            vlabel, alabel = "0:v", "0:a"
            total = durations[0]
            for i in range(1, len(segments)):
                d = transitions[i]
                if d <= 0:
                    d = 0.05  # xfade needs a duration; near-hard cut
                offset = max(0.0, total - d)
                vout, aout = f"vx{i}", f"ax{i}"
                fc.append(f"[{vlabel}][{i}:v]xfade=transition=fade:duration={d:.3f}:offset={offset:.3f}[{vout}]")
                fc.append(f"[{alabel}][{i}:a]acrossfade=d={d:.3f}[{aout}]")
                vlabel, alabel = vout, aout
                total = total + durations[i] - d
            fc.append(f"[{vlabel}]format=yuv420p[vout]")
            fc.append(f"[{alabel}]aresample=44100[aout]")
            cmd += ["-filter_complex", ";".join(fc), "-map", "[vout]", "-map", "[aout]",
                    "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
                    "-c:a", "aac", "-b:a", "160k", joined]
            _run(cmd)

        # Final pass: BGM mix + subtitle burn-in + delivery encode.
        subs = project.get("subtitles") or {}
        do_burn = subs.get("burnIn") if burn_subtitles is None else burn_subtitles
        bgm_tracks = project.get("audioTracks", [])
        cmd = [FFMPEG, "-y", "-v", "error", "-i", joined]
        for track in bgm_tracks:
            asset = assets[track["source"]["assetID"]]
            cmd += ["-i", asset_paths[asset["assetID"]]]
        fc = []
        if do_burn and subs.get("cues"):
            srt = os.path.join(workdir, "subs.srt")
            from .subtitles import cues_to_srt

            with open(srt, "w", encoding="utf-8") as f:
                f.write(cues_to_srt(subs["cues"]))
            style = subs.get("style", {})
            size = int(style.get("fontSize", 44))
            srt_esc = srt.replace("\\", "/").replace(":", "\\:").replace("'", "\\'")
            fc.append(f"[0:v]subtitles='{srt_esc}':force_style='FontSize={max(12, size // 2)},PrimaryColour=&HFFFFFF,OutlineColour=&H80000000,BorderStyle=1,Outline=2'[vsub]")
            vlabel = "vsub"
        else:
            vlabel = "0:v"
        if bgm_tracks:
            total_dur = project_duration(project)
            mix_inputs = ["[0:a]"]
            for j, track in enumerate(bgm_tracks):
                vol = float(track.get("volume", 1.0))
                if track.get("duckUnderVoice"):
                    vol *= 0.6  # v1 simplification of sidechain ducking (see BUILD-LOG)
                fade = float(track.get("fadeOut", 0.0))
                label = f"bgm{j}"
                parts = [f"volume={vol:.3f}", "aresample=44100"]
                if fade > 0 and total_dur > fade:
                    parts.append(f"afade=t=out:st={total_dur - fade:.3f}:d={fade:.3f}")
                fc.append(f"[{j + 1}:a]{','.join(parts)}[{label}]")
                mix_inputs.append(f"[{label}]")
            fc.append(
                f"{''.join(mix_inputs)}amix=inputs={len(mix_inputs)}:duration=first:dropout_transition=0[aout]"
            )
            alabel = "aout"
        else:
            alabel = "0:a"
        encoder = "h264_nvenc" if _nvenc_available() else "libx264"
        cmd += ["-filter_complex", ";".join(fc)] if fc else []
        cmd += ["-map", f"[{vlabel}]" if fc and do_burn and subs.get("cues") else vlabel,
                "-map", f"[{alabel}]" if bgm_tracks else alabel]
        if encoder == "h264_nvenc":
            cmd += ["-c:v", "h264_nvenc", "-preset", "p4", "-cq", "21"]
        else:
            cmd += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20"]
        cmd += ["-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", out_path]
        _run(cmd)
        info = probe(out_path)
        info["path"] = out_path
        info["encoder"] = encoder
        return info
    finally:
        if own_workdir:
            shutil.rmtree(workdir, ignore_errors=True)
