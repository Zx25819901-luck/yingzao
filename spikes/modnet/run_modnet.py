import time, numpy as np, onnxruntime as ort
from PIL import Image
import os
A = os.path.expanduser('~/workspace/clipai-ios/spikes/assets')
img = Image.open(f'{A}/portrait.jpg').convert('RGB')
W, H = img.size
x = img.resize((512, 512), Image.LANCZOS)
arr = (np.asarray(x).astype(np.float32) / 255.0 - 0.5) / 0.5
arr = arr.transpose(2, 0, 1)[None]
sess = ort.InferenceSession(f'{A}/modnet.onnx', providers=['CPUExecutionProvider'])
print('inputs:', [(i.name, i.shape) for i in sess.get_inputs()])
print('outputs:', [(o.name, o.shape) for o in sess.get_outputs()])
t0 = time.time(); sess.run(None, {sess.get_inputs()[0].name: arr}); t_warm = time.time() - t0
ts = []
for _ in range(3):
    t0 = time.time(); out = sess.run(None, {sess.get_inputs()[0].name: arr}); ts.append(time.time() - t0)
matte = out[0][0, 0]
print(f'warmup {t_warm:.2f}s, runs: {[f"{t:.2f}" for t in ts]}s')
m = Image.fromarray((np.clip(matte, 0, 1) * 255).astype(np.uint8)).resize((W, H), Image.LANCZOS)
m.save(os.path.expanduser('~/workspace/clipai-ios/spikes/modnet/matte.png'))
alpha = np.asarray(m).astype(np.float32) / 255.0
orig = np.asarray(img).astype(np.float32)
for name, bg in [('white', 255.0), ('gray', 128.0)]:
    comp = orig * alpha[..., None] + bg * (1 - alpha[..., None])
    Image.fromarray(comp.astype(np.uint8)).save(os.path.expanduser(f'~/workspace/clipai-ios/spikes/modnet/composite-{name}.jpg'), quality=92)
print('saved matte + composites')
