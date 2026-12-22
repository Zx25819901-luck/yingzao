import time, sys, wave
import numpy as np
from faster_whisper import WhisperModel

def load_wav(p):
    with wave.open(p) as w:
        n = w.getnframes()
        data = np.frombuffer(w.readframes(n), dtype=np.int16).astype(np.float32) / 32768.0
    return data

t0 = time.time()
model = WhisperModel('small', device='cpu', compute_type='int8')
print(f'model load: {time.time()-t0:.1f}s')
for path in sys.argv[1:]:
    audio = load_wav(path)
    dur = len(audio) / 16000
    t0 = time.time()
    segments, info = model.transcribe(audio, beam_size=5, vad_filter=True)
    segs = list(segments)
    dt = time.time() - t0
    print(f'--- {path.split("/")[-1]} audio={dur:.1f}s lang={info.language} p={info.language_probability:.2f} transcribe={dt:.1f}s rtf={dt/dur:.2f}')
    for s in segs:
        print(f'[{s.start:5.2f} -> {s.end:5.2f}] {s.text}')
