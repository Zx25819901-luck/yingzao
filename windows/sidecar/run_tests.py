"""YingZao sidecar test suite — run with the project venv:

    ~/workspace/venv-cut/bin/python run_tests.py

Every test prints PASS/FAIL with evidence; outputs land in test-output/.
Exit code 0 only when all tests pass.
"""
from __future__ import annotations

import copy
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from yingzao import (audio_intel, editor, photo, project_store,  # noqa: E402
                     subtitles, templates)
from yingzao.aitools import composite_over, inpaint_lama, matte_modnet, upscale  # noqa: E402
from yingzao.errors import ModelChecksumMismatch, ModelMissing  # noqa: E402
from yingzao.model_store import ModelStore  # noqa: E402

ROOT = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.normpath(os.path.join(ROOT, "..", ".."))
OUT = os.path.join(ROOT, "test-output")
SPIKES = os.path.join(REPO, "spikes")
os.makedirs(OUT, exist_ok=True)

RESULTS = []


def check(name, fn):
    try:
        evidence = fn()
        RESULTS.append((name, True, evidence))
        print(f"PASS {name} — {evidence}")
    except Exception as e:  # noqa: BLE001
        RESULTS.append((name, False, f"{type(e).__name__}: {e}"))
        print(f"FAIL {name} — {type(e).__name__}: {e}")


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-y", "-v", "error", *args], check=True)


def deep_equal(a, b, path=""):
    if isinstance(a, float) or isinstance(b, float):
        assert abs(float(a) - float(b)) < 1e-6, f"{path}: {a} != {b}"
    elif isinstance(a, dict):
        assert set(a) == set(b), f"{path}: keys {set(a)} != {set(b)}"
        for k in a:
            deep_equal(a[k], b[k], f"{path}/{k}")
    elif isinstance(a, list):
        assert len(a) == len(b), f"{path}: len {len(a)} != {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            deep_equal(x, y, f"{path}[{i}]")
    else:
        assert a == b, f"{path}: {a!r} != {b!r}"


# ---------------------------------------------------------------- schema

def t_schema_golden():
    for name in ("project-basic.clipproj.json", "applied-vlog-project.json"):
        with open(os.path.join(REPO, "shared", "golden", name), encoding="utf-8") as f:
            project_store.validate(json.load(f))
    for t in project_store.list_builtin_templates():
        assert t["templateID"] in {"vlog-beats-916", "photo-memories-916", "talking-head-916"}
    return "2 golden projects + 3 templates validate against shared schema"


def t_roundtrip_unknown_fields():
    p = project_store.load_project(os.path.join(REPO, "shared", "golden", "project-basic.clipproj.json"))
    tmp = os.path.join(OUT, "roundtrip.json")
    project_store.save_project(p, tmp)
    with open(tmp, encoding="utf-8") as f:
        q = json.load(f)
    assert q["x-custom-unknown-field"]["note"].startswith("未知欄位"), "unknown field lost"
    return "unknown field x-custom-unknown-field preserved through load/save"


def t_apply_template_golden():
    template = project_store.load_template("vlog-beats-916")
    with open(os.path.join(REPO, "shared", "golden", "apply-input-vlog.json"), encoding="utf-8") as f:
        apply_input = json.load(f)
    with open(os.path.join(REPO, "shared", "golden", "applied-vlog-project.json"), encoding="utf-8") as f:
        expected = json.load(f)
    got = templates.apply_template(template, apply_input)
    deep_equal(got, expected)
    return "apply_template(vlog) == golden applied project (incl. short-video min-duration rule)"


# ---------------------------------------------------------------- media fixtures

def make_fixtures():
    # clip A: 3s red testsrc with 440Hz tone; clip B: 3s smpte with 880Hz tone.
    ffmpeg("-f", "lavfi", "-i", "testsrc=duration=3:size=720x720:rate=30",
           "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
           "-c:v", "libx264", "-c:a", "aac", "-shortest", f"{OUT}/clipA.mp4")
    ffmpeg("-f", "lavfi", "-i", "smptebars=duration=3:size=720x720:rate=30",
           "-f", "lavfi", "-i", "sine=frequency=880:duration=3",
           "-c:v", "libx264", "-c:a", "aac", "-shortest", f"{OUT}/clipB.mp4")
    # speech-like: tone, silence, tone (6s) for silence detection.
    ffmpeg("-f", "lavfi", "-i", "sine=frequency=440:duration=2",
           "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo",
           "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
           "-filter_complex",
           "[1:a]atrim=0:2[a1];[0:a][a1][2:a]concat=n=3:v=0:a=1[a]", "-map", "[a]",
           f"{OUT}/tone-silence-tone.wav")
    # BGM: quiet sine loop 10s.
    ffmpeg("-f", "lavfi", "-i", "sine=frequency=220:duration=10",
           "-filter:a", "volume=0.3", f"{OUT}/bgm.m4a")


def t_silence():
    res = audio_intel.silence_segments(f"{OUT}/tone-silence-tone.wav", threshold_db=-38.0)
    assert res["silences"], "no silence found"
    s = res["silences"][0]
    assert 1.7 <= s["start"] <= 2.3 and 1.6 <= s["duration"] <= 2.4, f"bad range {s}"
    kept = sum(k["duration"] for k in res["keeps"])
    assert kept < res["duration"] - 1.0, "keeps should drop most of the silence"
    return f"silence range {s}, keeps total {kept:.2f}s of {res['duration']}s"


def t_highlights():
    joined = f"{OUT}/two-scenes.mp4"
    ffmpeg("-i", f"{OUT}/clipA.mp4", "-i", f"{OUT}/clipB.mp4",
           "-filter_complex", "[0:v][0:a][1:v][1:a]concat=n=2:v=1:a=1[v][a]",
           "-map", "[v]", "-map", "[a]", joined)
    segs = audio_intel.highlight_scores(joined)
    assert segs and all("scene" in s["signals"] for s in segs)
    top = segs[0]
    assert top["signals"]["scene"] > 0, "scene cut at the join not detected"
    return f"{len(segs)} windows scored, top={top}"


def _two_clip_project(with_transition=True, with_bgm=True, with_subs=True):
    p = project_store.new_project("測試專案")
    p["canvas"] = {"aspect": "1:1", "width": 720, "height": 720, "fps": 30}
    p["assets"] = [
        {"assetID": "a1", "type": "video", "file": "clipA.mp4", "duration": 3.0, "origin": "imported"},
        {"assetID": "a2", "type": "video", "file": "clipB.mp4", "duration": 3.0, "origin": "imported"},
        {"assetID": "am", "type": "audio", "file": "bgm.m4a", "duration": 10.0, "origin": "builtin"},
    ]
    eff = [{"type": "transition", "name": "crossDissolve", "duration": 0.5}] if with_transition else []
    p["clips"] = [
        {"clipID": "c1", "source": {"assetID": "a1"}, "sourceRange": {"start": 0.0, "duration": 3.0},
         "timelineStart": 0.0, "duration": 3.0, "speed": 1.0, "volume": 1.0, "effects": []},
        {"clipID": "c2", "source": {"assetID": "a2"}, "sourceRange": {"start": 0.0, "duration": 3.0},
         "timelineStart": 3.0, "duration": 3.0, "speed": 1.0, "volume": 1.0, "effects": eff},
    ]
    if with_bgm:
        p["audioTracks"] = [{"trackID": "bgm", "source": {"assetID": "am"}, "timelineStart": 0.0,
                             "volume": 0.35, "fadeOut": 1.0, "duckUnderVoice": True}]
    if with_subs:
        p["subtitles"] = {"source": "manual", "burnIn": True,
                          "style": {"fontSize": 44, "color": "#FFFFFF", "stroke": "#000000",
                                    "position": "bottom"},
                          "cues": [{"start": 0.3, "end": 2.0, "text": "第一段字幕測試"},
                                   {"start": 3.2, "end": 5.0, "text": "第二段字幕"}]}
    project_store.validate(p)
    return p


def t_export_full_pipeline():
    p = _two_clip_project()
    asset_paths = {"a1": f"{OUT}/clipA.mp4", "a2": f"{OUT}/clipB.mp4", "am": f"{OUT}/bgm.m4a"}
    info = editor.export_project(p, asset_paths, f"{OUT}/export-full.mp4")
    # 3 + 3 - 0.5 transition = 5.5s expected.
    assert info["duration"] and 5.2 <= info["duration"] <= 5.8, f"duration {info['duration']}"
    assert info["width"] == 720 and info["hasAudio"]
    return f"export ok: {info['duration']:.2f}s 720x720 encoder={info['encoder']} (xfade+bgm+burned subs)"


def t_kenburns_from_template():
    template = project_store.load_template("photo-memories-916")
    portrait = os.path.join(SPIKES, "assets", "portrait.jpg")
    apply_input = {
        "projectID": "test-kenburns", "title": "回憶測試", "createdAt": "2026-12-22T16:00:00+08:00",
        "assets": [
            {"assetID": f"p{i}", "type": "photo", "file": f"portrait.jpg", "origin": "imported"}
            for i in range(1, 5)
        ] + [{"assetID": "am", "type": "audio", "file": "bgm.m4a", "duration": 10.0, "origin": "builtin"}],
        "slotAssignments": {f"s{i}": f"p{i}" for i in range(1, 5)},
        "musicAssetID": "am",
    }
    proj = templates.apply_template(template, apply_input)
    # Shorten to 1.2s per photo to keep the CPU test fast; structure unchanged.
    for c in proj["clips"]:
        c["duration"] = 1.2
    asset_paths = {f"p{i}": portrait for i in range(1, 5)}
    asset_paths["am"] = f"{OUT}/bgm.m4a"
    info = editor.export_project(proj, asset_paths, f"{OUT}/export-kenburns.mp4")
    # 4 photos x 1.2s - 3 cross-dissolves x 0.6s = 3.0s expected.
    assert info["duration"] and 2.7 <= info["duration"] <= 3.3, f"duration {info['duration']}"
    assert (info["width"], info["height"]) == (1080, 1920)
    return f"ken burns slideshow ok: {info['duration']:.2f}s 1080x1920 from 4 photos (transitions overlap accounted)"


# ---------------------------------------------------------------- photo / AI

def t_photo_filters_and_warp():
    from PIL import Image

    img = Image.open(os.path.join(SPIKES, "assets", "portrait.jpg"))
    filtered = photo.apply_filter_chain(img, [
        {"kind": "exposure", "params": {"ev": 0.3}},
        {"kind": "vibrance", "params": {"amount": 0.3}},
        {"kind": "warmth", "params": {"amount": 0.2}},
        {"kind": "vignette", "params": {"amount": 0.3}},
    ])
    filtered.save(f"{OUT}/photo-filtered.jpg", quality=90)
    import numpy as np

    diff = np.abs(np.asarray(filtered, dtype=np.int16) - np.asarray(img.convert("RGB"), dtype=np.int16)).mean()
    assert diff > 1.0, "filter chain had no visible effect"
    warped = photo.apply_warp(img, [
        {"center": [0.5, 0.45], "radius": 0.18, "vector": [-0.02, 0.0], "falloff": 0.7}
    ])
    warped.save(f"{OUT}/photo-warped.jpg", quality=90)
    assert warped.size == img.size
    wdiff = np.abs(np.asarray(warped, dtype=np.int16) - np.asarray(img.convert("RGB"), dtype=np.int16)).mean()
    assert wdiff > 0.05, "warp had no effect"
    return f"filter mean|diff|={diff:.2f}, warp mean|diff|={wdiff:.3f}, sizes preserved"


def t_modnet_matte():
    from PIL import Image

    img = Image.open(os.path.join(SPIKES, "assets", "portrait.jpg"))
    rgba = matte_modnet(img, os.path.join(SPIKES, "assets", "modnet.onnx"))
    rgba.save(f"{OUT}/matte.png")
    import numpy as np

    alpha = np.asarray(rgba.split()[3]).astype(np.float32) / 255.0
    assert 0.05 < alpha.mean() < 0.95, f"degenerate matte mean={alpha.mean()}"
    comp = composite_over(rgba, Image.new("RGB", img.size, (128, 128, 128)))
    comp.save(f"{OUT}/composite.jpg", quality=90)
    return f"matte mean alpha={alpha.mean():.3f}, composite saved"


def t_lama_inpaint():
    from PIL import Image, ImageDraw

    img = Image.open(os.path.join(SPIKES, "assets", "beach.jpg"))
    # Mask a patch fully inside one 512 tile (tile origin 512,1536 area).
    mask = Image.new("L", img.size, 0)
    d = ImageDraw.Draw(mask)
    d.rectangle([600, 1600, 900, 1900], fill=255)
    out = inpaint_lama(img, mask, os.path.join(SPIKES, "assets", "lama_fp32.onnx"))
    out.crop((512, 1536, 1400, 2200)).save(f"{OUT}/lama-region.jpg", quality=90)
    import numpy as np

    before = np.asarray(img.crop((600, 1600, 900, 1900)), dtype=np.int16)
    after = np.asarray(out.crop((600, 1600, 900, 1900)), dtype=np.int16)
    assert np.abs(after - before).mean() > 0.5, "masked region unchanged"
    outside = np.abs(np.asarray(out, dtype=np.int16) - np.asarray(img.convert("RGB"), dtype=np.int16))
    assert outside[:1500].mean() < 0.01, "unmasked region was modified"
    return "masked region repainted, unmasked region untouched"


def t_upscale_missing_model():
    from PIL import Image

    try:
        upscale(Image.new("RGB", (64, 64)), None)
    except ModelMissing as e:
        return f"upscale without package raises ModelMissing({e.package_id}) as designed"
    raise AssertionError("upscale should have raised ModelMissing")


def t_model_store():
    with tempfile.TemporaryDirectory() as td:
        src = os.path.join(SPIKES, "assets", "modnet.onnx")
        catalog = {"catalogVersion": 1, "packages": [
            {"packageID": "modnet", "version": "1.0.0", "license": "Apache-2.0",
             "delivery": "download", "requiredByFeatures": ["matting"],
             "artifacts": [{"platform": "windows", "format": "onnx", "status": "ready",
                            "url": "file://" + src,
                            "sha256": "07c308cf0fc7e6e8b2065a12ed7fc07e1de8febb7dc7839d7b7f15dd66584df9",
                            "sizeBytes": 25888640}]},
            {"packageID": "broken", "version": "1.0.0", "license": "MIT",
             "delivery": "download", "requiredByFeatures": [],
             "artifacts": [{"platform": "windows", "format": "onnx", "status": "ready",
                            "url": "file://" + src, "sha256": "0" * 64, "sizeBytes": 1}]},
        ]}
        store = ModelStore(td, catalog=catalog)
        store.install("modnet")
        assert store.is_installed("modnet")
        mp = store.model_path("modnet")
        assert mp.endswith(".onnx") and os.path.exists(mp), mp
        try:
            store.install("broken")
            raise AssertionError("checksum mismatch not detected")
        except ModelChecksumMismatch:
            pass
        # Real shared catalog: pending packages must refuse.
        real = ModelStore(td)
        try:
            real.install("inswapper-128")
            raise AssertionError("pending package should refuse")
        except ModelMissing:
            pass
    return "install+verify ok; checksum mismatch rejected; pending package raises ModelMissing"


def t_whisper_traditional():
    model_dir = os.path.expanduser(
        "~/.cache/huggingface/hub/models--Systran--faster-whisper-small/"
        "snapshots/536b0662742c02347bc0e980a01041f333bce120")
    cues = subtitles.transcribe(os.path.join(SPIKES, "whisper", "greeting-16k.wav"),
                                model_dir=model_dir)
    text = "".join(c["text"] for c in cues)
    assert cues, "no cues"
    assert "語音" in text or "說話" in text, f"unexpected text: {text}"
    assert "语音" not in text and "说话" not in text, f"simplified leaked: {text}"
    srt = subtitles.cues_to_srt(cues)
    assert " --> " in srt
    return f"{len(cues)} cues, traditional verified: {text[:40]}"


def t_server_smoke():
    from yingzao import server as srv

    with tempfile.TemporaryDirectory() as td:
        server = srv.serve(port=0, workspace=os.path.join(td, "ws"),
                           model_root=os.path.join(td, "models"), token="test-token")
        import threading

        th = threading.Thread(target=server.serve_forever, daemon=True)
        th.start()
        port = server.server_address[1]
        base = f"http://127.0.0.1:{port}"

        def call(method, path, payload=None, token="test-token"):
            req = urllib.request.Request(base + path, method=method)
            req.add_header("X-YingZao-Token", token)
            data = None
            if payload is not None:
                data = json.dumps(payload).encode()
                req.add_header("Content-Type", "application/json")
            with urllib.request.urlopen(req, data=data, timeout=30) as resp:
                return json.loads(resp.read())

        health = call("GET", "/health", token="")
        assert health["ok"]
        try:
            call("GET", "/templates", token="wrong")
            raise AssertionError("auth not enforced")
        except urllib.error.HTTPError as e:
            assert e.code == 401
        templates_resp = call("GET", "/templates")
        assert len(templates_resp["templates"]) == 3
        created = call("POST", "/projects", {"title": "API 測試"})
        assert created["project"]["title"] == "API 測試"
        providers = call("GET", "/providers")
        assert {p["providerID"] for p in providers["providers"]} == {
            "openai", "google-gemini", "claude-dispatch"}
        server.shutdown()
    return "health/auth/templates/projects/providers endpoints ok"


def main():
    make_fixtures()
    check("schema-golden", t_schema_golden)
    check("roundtrip-unknown-fields", t_roundtrip_unknown_fields)
    check("apply-template-golden", t_apply_template_golden)
    check("silence-segments", t_silence)
    check("highlight-scores", t_highlights)
    check("export-full-pipeline", t_export_full_pipeline)
    check("kenburns-template-export", t_kenburns_from_template)
    check("photo-filters-warp", t_photo_filters_and_warp)
    check("modnet-matte", t_modnet_matte)
    check("lama-inpaint", t_lama_inpaint)
    check("upscale-missing-model", t_upscale_missing_model)
    check("model-store", t_model_store)
    check("whisper-traditional", t_whisper_traditional)
    check("server-smoke", t_server_smoke)
    failed = [r for r in RESULTS if not r[1]]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
