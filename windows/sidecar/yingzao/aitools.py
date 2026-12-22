"""AIToolsModule (Windows) — ONNX Runtime inference features.

Providers: CUDA -> DirectML -> CPU fallback chain (ARCHITECTURE-PC.md §2.2).
All sessions go through this module; only one heavy model is kept resident
at a time (4GB VRAM budget on the target GTX 1650).
"""
from __future__ import annotations

import threading

import numpy as np
import onnxruntime as ort
from PIL import Image

from .errors import ModelMissing

_LOCK = threading.Lock()
_SESSIONS: dict[str, ort.InferenceSession] = {}


def available_providers() -> list[str]:
    return ort.get_available_providers()


def provider_chain() -> list[str]:
    avail = ort.get_available_providers()
    chain = [p for p in ("CUDAExecutionProvider", "DmlExecutionProvider",
                         "CPUExecutionProvider") if p in avail]
    return chain or ["CPUExecutionProvider"]


def _session(key: str, model_path: str) -> ort.InferenceSession:
    with _LOCK:
        if key not in _SESSIONS:
            _SESSIONS.clear()  # one heavy model resident at a time
            _SESSIONS[key] = ort.InferenceSession(model_path, providers=provider_chain())
        return _SESSIONS[key]


# ------------------------------------------------------------------ MODNet

def matte_modnet(image: Image.Image, model_path: str) -> Image.Image:
    """Portrait matting. Returns an RGBA image (alpha = MODNet matte).

    Preprocessing per the spike: resize 512x512, normalize (x-0.5)/0.5.
    """
    img = image.convert("RGB")
    w, h = img.size
    x = img.resize((512, 512), Image.LANCZOS)
    arr = (np.asarray(x).astype(np.float32) / 255.0 - 0.5) / 0.5
    arr = arr.transpose(2, 0, 1)[None]
    sess = _session("modnet", model_path)
    out = sess.run(None, {sess.get_inputs()[0].name: arr})[0]
    matte = out[0, 0]
    m = Image.fromarray((np.clip(matte, 0, 1) * 255).astype(np.uint8)).resize(
        (w, h), Image.LANCZOS
    )
    rgba = img.convert("RGBA")
    rgba.putalpha(m)
    return rgba


def composite_over(foreground_rgba: Image.Image, background: Image.Image) -> Image.Image:
    bg = background.convert("RGB").resize(foreground_rgba.size, Image.LANCZOS)
    alpha = np.asarray(foreground_rgba.split()[3]).astype(np.float32) / 255.0
    fg = np.asarray(foreground_rgba.convert("RGB")).astype(np.float32)
    bga = np.asarray(bg).astype(np.float32)
    out = fg * alpha[..., None] + bga * (1 - alpha[..., None])
    return Image.fromarray(out.astype(np.uint8))


# -------------------------------------------------------------------- LaMa

def inpaint_lama(image: Image.Image, mask: Image.Image, model_path: str,
                 tile: int = 512) -> Image.Image:
    """Inpaint masked regions. HARD RULE (SPIKE-REPORT): inputs are [0,1].

    The ONNX model has a fixed 512x512 input, so we run a crop->infer->paste
    tiling pass over each masked tile (same approach validated in the spike).
    """
    img = image.convert("RGB")
    w, h = img.size
    mask_arr = np.asarray(mask.convert("L").resize((w, h), Image.NEAREST))
    sess = _session("lama", model_path)
    result = img.copy()
    # Collect tile origins covering all masked pixels, snapped to a grid.
    ys, xs = np.where(mask_arr > 0)
    if len(xs) == 0:
        return result
    origins = set()
    for gx in range(0, w, tile):
        for gy in range(0, h, tile):
            if mask_arr[gy:gy + tile, gx:gx + tile].any():
                origins.add((gx, gy))
    for gx, gy in sorted(origins):
        # Clamp the tile window inside the image.
        x0 = min(gx, max(0, w - tile))
        y0 = min(gy, max(0, h - tile))
        crop = img.crop((x0, y0, x0 + tile, y0 + tile))
        if crop.size != (tile, tile):
            padded = Image.new("RGB", (tile, tile), (0, 0, 0))
            padded.paste(crop, (0, 0))
            crop = padded
        cmask = Image.fromarray(mask_arr[y0:y0 + tile, x0:x0 + tile]).resize((tile, tile), Image.NEAREST)
        x = np.asarray(crop).astype(np.float32).transpose(2, 0, 1)[None] / 255.0
        m = (np.asarray(cmask).astype(np.float32) / 255.0)[None, None]
        out = sess.run(None, {"image": x, "mask": m})[0]
        res = out[0].transpose(1, 2, 0)
        if res.max() <= 1.5:
            res = res * 255.0
        res_img = Image.fromarray(np.clip(res, 0, 255).astype(np.uint8))
        blend_mask = cmask.resize(crop.size if crop.size == (tile, tile) else (tile, tile))
        region = result.crop((x0, y0, x0 + tile, y0 + tile))
        if region.size != (tile, tile):
            canvas = Image.new("RGB", (tile, tile), (0, 0, 0))
            canvas.paste(region, (0, 0))
            region = canvas
        merged = Image.composite(res_img, region, blend_mask)
        result.paste(merged.crop((0, 0, min(tile, w - x0), min(tile, h - y0))), (x0, y0))
    return result


# --------------------------------------------------------------- super-res

def upscale(image: Image.Image, model_path: str | None, scale: int = 4,
            tile: int = 512, overlap: int = 16) -> Image.Image:
    """Tiled super-resolution via any ESRGAN-style ONNX model (NCHW [0,1] in,
    scale x output). Raises ModelMissing while the Windows ESRGAN package is
    still pending-packaging in the shared catalog — never silently fakes it.
    """
    if not model_path:
        raise ModelMissing("realesrgan-x4plus")
    sess = _session("esrgan", model_path)
    img = image.convert("RGB")
    w, h = img.size
    out = Image.new("RGB", (w * scale, h * scale))
    for gy in range(0, h, tile - overlap):
        for gx in range(0, w, tile - overlap):
            x0, y0 = gx, gy
            x1, y1 = min(w, gx + tile), min(h, gy + tile)
            crop = img.crop((x0, y0, x1, y1))
            cw, ch = crop.size
            x = np.asarray(crop).astype(np.float32).transpose(2, 0, 1)[None] / 255.0
            res = sess.run(None, {sess.get_inputs()[0].name: x})[0]
            res = res[0].transpose(1, 2, 0)
            if res.max() <= 1.5:
                res = res * 255.0
            res_img = Image.fromarray(np.clip(res, 0, 255).astype(np.uint8))
            # Paste only the non-overlap core (except at edges).
            px0 = 0 if x0 == 0 else overlap * scale
            py0 = 0 if y0 == 0 else overlap * scale
            core = res_img.crop((px0, py0, cw * scale, ch * scale))
            out.paste(core, (x0 * scale + px0, y0 * scale + py0))
            if x1 >= w:
                break
        # loop guards
    return out
