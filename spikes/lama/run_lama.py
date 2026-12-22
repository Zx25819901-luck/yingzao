import time, os
import numpy as np, onnxruntime as ort
from PIL import Image, ImageDraw
S = os.path.expanduser('~/workspace/clipai-ios/spikes')
img = Image.open(f'{S}/assets/beach.jpg').convert('RGB')
W, H = img.size  # 1728x2304
# crop around the straw hat (bottom-right)
box = (900, 1500, 1728, 2304)
crop = img.crop(box)
cw, ch = crop.size
crop512 = crop.resize((512, 512), Image.LANCZOS)
# mask in 512 coords: hat region (orig x 950..1728, y 2030..2304) -> crop -> 512 scale
mx0 = int((950 - 900) / cw * 512); my0 = int((2030 - 1500) / ch * 512)
mask = Image.new('L', (512, 512), 0)
d = ImageDraw.Draw(mask)
d.rectangle([mx0, my0, 512, 512], fill=255)
mask.save(f'{S}/lama/mask-512.png')
crop512.save(f'{S}/lama/crop-before.jpg', quality=92)
x = np.asarray(crop512).astype(np.float32).transpose(2, 0, 1)[None] / 255.0
m = (np.asarray(mask).astype(np.float32) / 255.0)[None, None]
sess = ort.InferenceSession(f'{S}/assets/lama_fp32.onnx', providers=['CPUExecutionProvider'])
t0 = time.time()
out = sess.run(None, {'image': x, 'mask': m})[0]
dt = time.time() - t0
res = out[0].transpose(1, 2, 0)
print(f'infer {dt:.2f}s, out range {res.min():.1f}..{res.max():.1f}')
if res.max() <= 1.5: res = res * 255.0
res_img = Image.fromarray(np.clip(res, 0, 255).astype(np.uint8))
res_img.save(f'{S}/lama/crop-after.jpg', quality=92)
# composite masked area back at full crop res
res_full = res_img.resize((cw, ch), Image.LANCZOS)
mask_full = mask.resize((cw, ch), Image.NEAREST)
full = img.copy()
full.paste(res_full, (box[0], box[1]), mask_full)
full.save(f'{S}/lama/result-full.jpg', quality=92)
print('saved crop-before/after + result-full')
