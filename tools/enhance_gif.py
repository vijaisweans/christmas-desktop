"""Turns santa_water.gif into smooth, clean PNG frames for the app (santa_gif/gs_000.png ...).

Quality steps per GIF frame:
  1. decontaminate edge colours (transparent pixels take the nearest opaque colour, no dark/white fringe)
  2. remove GIF dithering/banding (light non-local-means denoise)
  3. upscale x2 (Lanczos) + gentle unsharp mask
  4. anti-aliased alpha (the GIF's 1-bit mask is smoothed instead of staircase edges)
  5. optical-flow in-between frames (INBETWEEN per gap) so the walk plays smoothly
  6. downsample to the stored size (OUT_SCALE x original) with area filtering
Usage:  python3 tools/enhance_gif.py [santa_water.gif] [santa_gif]
"""
import sys, os, glob
import numpy as np, cv2
from PIL import Image, ImageSequence
from scipy import ndimage as ndi

SRC = sys.argv[1] if len(sys.argv) > 1 else "santa_water.gif"
DST = sys.argv[2] if len(sys.argv) > 2 else "santa_gif"
UP, OUT_SCALE, INBETWEEN = 2, 1.25, 2          # 2 in-betweens per gap -> 3x the frames

def frames(path):
    im = Image.open(path)
    return [np.array(f.convert("RGBA")) for f in ImageSequence.Iterator(im)]

def enhance(rgba):
    h, w = rgba.shape[:2]
    rgb = rgba[..., :3].copy(); mask = rgba[..., 3] > 127
    _, idx = ndi.distance_transform_edt(~mask, return_indices=True)
    rgb = rgb[idx[0], idx[1]]                                                 # 1. edge decontamination
    rgb = cv2.fastNlMeansDenoisingColored(rgb, None, 4, 4, 5, 15)             # 2. de-dither
    W, H = w * UP, h * UP
    up = cv2.resize(rgb, (W, H), interpolation=cv2.INTER_LANCZOS4)          # 3. upscale + sharpen
    blur = cv2.GaussianBlur(up, (0, 0), 1.3)
    up = cv2.addWeighted(up, 1.45, blur, -0.45, 0)
    a = cv2.resize(mask.astype(np.float32), (W, H), interpolation=cv2.INTER_CUBIC)   # 4. smooth alpha
    a = cv2.GaussianBlur(a, (0, 0), 0.9 * UP / 2)
    a = np.clip((a - 0.52) * 2.6 + 0.5, 0, 1)
    return np.dstack([up.astype(np.float32) / 255, a])

def premul(x): return np.dstack([x[..., :3] * x[..., 3:4], x[..., 3:4]])
def unpremul(x):
    a = x[..., 3:4]
    return np.dstack([np.where(a > 1e-4, x[..., :3] / np.maximum(a, 1e-4), 0), a])

def gray(x):  # composite over mid grey for flow estimation
    c = x[..., :3] * x[..., 3:4] + 0.5 * (1 - x[..., 3:4])
    return (cv2.cvtColor((c * 255).astype(np.uint8), cv2.COLOR_RGB2GRAY))

dis = cv2.DISOpticalFlow_create(cv2.DISOPTICAL_FLOW_PRESET_MEDIUM)
def inbetween(A, B, t):
    fab = dis.calc(gray(A), gray(B), None); fba = dis.calc(gray(B), gray(A), None)
    H, W = A.shape[:2]
    gx, gy = np.meshgrid(np.arange(W, dtype=np.float32), np.arange(H, dtype=np.float32))
    def warp(img, flow, s):
        return cv2.remap(img, gx + s * flow[..., 0], gy + s * flow[..., 1], cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT)
    Pa, Pb = premul(A), premul(B)
    Ia = warp(Pa, fba, t); Ib = warp(Pb, fab, 1 - t)
    return unpremul((1 - t) * Ia + t * Ib)

def save(x, path, size):
    x8 = (np.clip(x, 0, 1) * 255 + 0.5).astype(np.uint8)
    img = cv2.resize(x8, size, interpolation=cv2.INTER_AREA)
    Image.fromarray(img, "RGBA").save(path, optimize=True)

src = frames(SRC)
h, w = src[0].shape[:2]
size = (round(w * OUT_SCALE), round(h * OUT_SCALE))
enh = [enhance(f) for f in src]
os.makedirs(DST, exist_ok=True)
for old in glob.glob(os.path.join(DST, "gs_*.png")): os.remove(old)
n = 0
for i in range(len(enh)):
    A, B = enh[i], enh[(i + 1) % len(enh)]
    save(A, os.path.join(DST, f"gs_{n:03d}.png"), size); n += 1
    for k in range(1, INBETWEEN + 1):
        save(inbetween(A, B, k / (INBETWEEN + 1)), os.path.join(DST, f"gs_{n:03d}.png"), size); n += 1
print(f"{n} frames, {size[0]}x{size[1]} -> {DST}/")
