#!/usr/bin/env python3
"""InSwapper similarity test (CPU fallback run — no GPU rental channel available
to this agent; inswapper math is hardware-independent, only speed differs).

- Source faces: sisters' locked benchmark photos
- Targets: the other sister's benchmark photo (hardest realistic case)
- Metric: ArcFace (buffalo_l w600k_r50) cosine similarity, with same-person
  cross-photo calibration pairs and a different-person baseline.
"""
import json, time, sys
import numpy as np
import cv2
from PIL import Image
import insightface
from insightface.app import FaceAnalysis

ROOT = "/home/hatch/workspace/clipai-ios/spikes/rented-gpu"
GAL = "/home/hatch/workspace/sisters/benchmark-gallery"
YILI = "/home/hatch/workspace/threads-yili"

PHOTOS = {
    "lizhuen_standard": f"{GAL}/lizhuen-self-standard.webp",
    "lizhuen_cafe":     f"{GAL}/lizhuen-cafe.webp",
    "lizhuen_bookstore":f"{GAL}/lizhuen-bookstore.webp",
    "yili_starbucks":   f"{YILI}/cafe-starbucks-benchmark.webp",
    "yili_bookstore":   f"{GAL}/yili-bookstore.webp",
    "yili_cafe":        f"{GAL}/yili-cafe.webp",
}

def load(path):
    img = cv2.imread(path, cv2.IMREAD_COLOR)
    if img is None:  # webp fallback via PIL
        img = cv2.cvtColor(np.array(Image.open(path).convert("RGB")), cv2.COLOR_RGB2BGR)
    return img

def cos(a, b):
    return float(np.dot(a, b) / (np.linalg.norm(a) * np.linalg.norm(b)))

def main():
    app = FaceAnalysis(name="buffalo_l", providers=["CPUExecutionProvider"])
    app.prepare(ctx_id=-1, det_size=(640, 640))
    swapper = insightface.model_zoo.get_model(f"{ROOT}/models/inswapper_128.onnx",
                                              providers=["CPUExecutionProvider"])

    imgs, faces, embs = {}, {}, {}
    for k, p in PHOTOS.items():
        imgs[k] = load(p)
        fs = app.get(imgs[k])
        if not fs:
            print(f"!! no face detected in {k} ({p})"); sys.exit(1)
        faces[k] = max(fs, key=lambda f: (f.bbox[2]-f.bbox[0])*(f.bbox[3]-f.bbox[1]))
        embs[k] = faces[k].normed_embedding
        print(f"face ok: {k}  det_score={faces[k].det_score:.3f}")

    calib = {
        "same_person_lizhuen (standard vs cafe)": cos(embs["lizhuen_standard"], embs["lizhuen_cafe"]),
        "same_person_yili (starbucks vs cafe)":   cos(embs["yili_starbucks"], embs["yili_cafe"]),
        "diff_person (lizhuen vs yili)":          cos(embs["lizhuen_standard"], embs["yili_starbucks"]),
    }
    print(json.dumps(calib, indent=2))

    results = {}
    jobs = [
        ("swap_lizhuen_into_yili", "lizhuen_standard", "yili_bookstore"),
        ("swap_yili_into_lizhuen", "yili_starbucks",   "lizhuen_cafe"),
    ]
    for name, src_k, tgt_k in jobs:
        t0 = time.time()
        out = swapper.get(imgs[tgt_k].copy(), faces[tgt_k], faces[src_k], paste_back=True)
        dt = time.time() - t0
        out_path = f"{ROOT}/inswapper/{name}.jpg"
        cv2.imwrite(out_path, out)
        fs = app.get(out)
        r_emb = max(fs, key=lambda f: (f.bbox[2]-f.bbox[0])*(f.bbox[3]-f.bbox[1])).normed_embedding
        results[name] = {
            "source": src_k, "target": tgt_k, "seconds_cpu_single_image": round(dt, 2),
            "cos_result_vs_source": round(cos(r_emb, embs[src_k]), 4),
            "cos_result_vs_target_original": round(cos(r_emb, embs[tgt_k]), 4),
            "output": out_path,
        }
        # 3-panel comparison: source | target | result (face crops + full)
        def panel(img, face, size=420):
            x0, y0, x1, y1 = [int(v) for v in face.bbox]
            pad = int(0.35 * max(x1-x0, y1-y0))
            x0, y0 = max(0, x0-pad), max(0, y0-pad)
            x1, y1 = min(img.shape[1], x1+pad), min(img.shape[0], y1+pad)
            return cv2.resize(img[y0:y1, x0:x1], (size, size))
        r_face = max(fs, key=lambda f: (f.bbox[2]-f.bbox[0])*(f.bbox[3]-f.bbox[1]))
        comp = np.hstack([panel(imgs[src_k], faces[src_k]),
                          panel(imgs[tgt_k], faces[tgt_k]),
                          panel(out, r_face)])
        cv2.imwrite(f"{ROOT}/inswapper/{name}_compare_src-tgt-result.jpg", comp)
        print(name, json.dumps(results[name]))

    report = {"calibration": {k: round(v, 4) for k, v in calib.items()}, "swaps": results,
              "note": "CPU run on assistant VM (4 vCPU). Similarity is model math, identical on GPU; only speed differs."}
    with open(f"{ROOT}/inswapper/similarity_report.json", "w") as f:
        json.dump(report, f, indent=2, ensure_ascii=False)
    print("DONE")

if __name__ == "__main__":
    main()
