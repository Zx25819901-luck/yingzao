"""PhotoModule (Windows) — filter chain + liquify warp.

FilterStep kinds are shared with the iOS FilterEngine (Core Image). The
Windows implementation uses Pillow/numpy; the FFmpeg mapping for video clips
lives in `vf_for_chain` and is used by editor.py so both paths agree.

Kinds (v1):
  exposure  {ev}        -> brightness multiplier 2**ev (photo) / eq (video)
  vibrance  {amount}    -> saturation scaled by (1 + amount), weighted to
                           protect already-saturated pixels (photo approx)
  warmth    {amount}    -> R/B channel gain shift
  vignette  {amount}    -> radial darkening
  contrast  {amount}    -> S-curve strength
  sharpen   {amount}    -> unsharp mask (photo only; video: unsharp filter)
"""
from __future__ import annotations

import numpy as np
from PIL import Image, ImageEnhance, ImageFilter

from .errors import AssetUnreadable


# ---------------------------------------------------------------- filters

def apply_filter_chain(img: Image.Image, chain: list[dict]) -> Image.Image:
    out = img.convert("RGB")
    for step in chain or []:
        kind = step.get("kind")
        params = step.get("params", {})
        if kind == "exposure":
            ev = float(params.get("ev", 0.0))
            out = ImageEnhance.Brightness(out).enhance(2.0**ev)
        elif kind == "vibrance":
            amount = float(params.get("amount", 0.0))
            out = _vibrance(out, amount)
        elif kind == "warmth":
            out = _warmth(out, float(params.get("amount", 0.0)))
        elif kind == "vignette":
            out = _vignette(out, float(params.get("amount", 0.0)))
        elif kind == "contrast":
            amount = float(params.get("amount", 0.0))
            out = ImageEnhance.Contrast(out).enhance(1.0 + amount)
        elif kind == "sharpen":
            amount = float(params.get("amount", 0.0))
            if amount > 0:
                out = out.filter(ImageFilter.UnsharpMask(radius=2, percent=int(150 * amount), threshold=2))
        else:
            raise AssetUnreadable(f"unknown filter kind: {kind}")
    return out


def _vibrance(img: Image.Image, amount: float) -> Image.Image:
    arr = np.asarray(img).astype(np.float32) / 255.0
    gray = arr.mean(axis=2, keepdims=True)
    sat = (arr.max(axis=2, keepdims=True) - arr.min(axis=2, keepdims=True))
    weight = 1.0 - sat  # boost dull pixels more
    out = gray + (arr - gray) * (1.0 + amount * (0.5 + 0.5 * weight))
    return Image.fromarray((np.clip(out, 0, 1) * 255).astype(np.uint8))


def _warmth(img: Image.Image, amount: float) -> Image.Image:
    arr = np.asarray(img).astype(np.float32)
    arr[..., 0] *= 1.0 + 0.15 * amount
    arr[..., 2] *= 1.0 - 0.15 * amount
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))


def _vignette(img: Image.Image, amount: float) -> Image.Image:
    w, h = img.size
    y, x = np.mgrid[0:h, 0:w]
    cx, cy = w / 2.0, h / 2.0
    r = np.sqrt(((x - cx) / (w * 0.75)) ** 2 + ((y - cy) / (h * 0.75)) ** 2)
    mask = 1.0 - amount * np.clip(r - 0.6, 0, 1) ** 2
    arr = np.asarray(img).astype(np.float32) * mask[..., None]
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))


def vf_for_chain(chain: list[dict]) -> str:
    """Map a FilterStep chain to an FFmpeg video-filter string (may be '')."""
    parts: list[str] = []
    for step in chain or []:
        kind = step.get("kind")
        params = step.get("params", {})
        if kind == "exposure":
            ev = float(params.get("ev", 0.0))
            parts.append(f"eq=brightness={ev * 0.2:.4f}")
        elif kind == "vibrance":
            amount = float(params.get("amount", 0.0))
            parts.append(f"eq=saturation={1.0 + amount:.4f}")
        elif kind == "warmth":
            amount = float(params.get("amount", 0.0))
            parts.append(
                f"colorbalance=rs={0.12 * amount:.4f}:bs={-0.12 * amount:.4f}"
            )
        elif kind == "vignette":
            amount = float(params.get("amount", 0.0))
            parts.append(f"vignette=angle={3.14159 / 5 * (1 + amount):.4f}")
        elif kind == "contrast":
            amount = float(params.get("amount", 0.0))
            parts.append(f"eq=contrast={1.0 + amount:.4f}")
        elif kind == "sharpen":
            amount = float(params.get("amount", 0.0))
            if amount > 0:
                parts.append(f"unsharp=5:5:{amount:.3f}")
        else:
            raise AssetUnreadable(f"unknown filter kind: {kind}")
    return ",".join(parts)


# ---------------------------------------------------------------- warp

def apply_warp(img: Image.Image, operations: list[dict]) -> Image.Image:
    """Liquify warp (inverse mapping, smooth falloff).

    Each operation: center (normalized 0..1), radius (normalized, relative to
    image width), vector (normalized shift), falloff 0..1 (higher = tighter).
    For every output pixel we compute the displacement field contribution and
    sample the source at (p - disp) — the standard push/pull liquify used by
    the Web beauty editor (validated flow: landmarks -> local warp -> smooth
    falloff). Implemented with numpy remap via PIL resize-free sampling.
    """
    if not operations:
        return img
    w, h = img.size
    arr = np.asarray(img.convert("RGB"))
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    disp_x = np.zeros((h, w), dtype=np.float32)
    disp_y = np.zeros((h, w), dtype=np.float32)
    for op in operations:
        cx, cy = float(op["center"][0]) * w, float(op["center"][1]) * h
        radius = max(1.0, float(op["radius"]) * w)
        vx, vy = float(op["vector"][0]) * w, float(op["vector"][1]) * h
        falloff = float(op.get("falloff", 0.7))
        dx = xx - cx
        dy = yy - cy
        dist2 = dx * dx + dy * dy
        inside = dist2 < radius * radius
        if not inside.any():
            continue
        # Smooth (cosine) falloff, exponent shaped by `falloff`.
        t = np.sqrt(dist2[inside]) / radius
        weight = (0.5 + 0.5 * np.cos(np.pi * t)) ** (0.5 + falloff)
        disp_x[inside] += vx * weight
        disp_y[inside] += vy * weight
    src_x = np.clip(xx - disp_x, 0, w - 1)
    src_y = np.clip(yy - disp_y, 0, h - 1)
    # Bilinear sample.
    x0 = np.floor(src_x).astype(np.int32)
    y0 = np.floor(src_y).astype(np.int32)
    x1 = np.clip(x0 + 1, 0, w - 1)
    y1 = np.clip(y0 + 1, 0, h - 1)
    fx = (src_x - x0)[..., None]
    fy = (src_y - y0)[..., None]
    top = arr[y0, x0] * (1 - fx) + arr[y0, x1] * fx
    bot = arr[y1, x0] * (1 - fx) + arr[y1, x1] * fx
    out = top * (1 - fy) + bot * fy
    return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8))
