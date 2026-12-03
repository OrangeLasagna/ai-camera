// On-device perception: MediaPipe pose + objects, plus cheap scene statistics.
// All outputs are in frame-normalised coordinates (0..1, y down, 3:4 portrait frame).
import { FilesetResolver, PoseLandmarker, ObjectDetector } from '../vendor/mediapipe/vision_bundle.mjs';

const MODEL_BASE = window.ALPHA_MODEL_BASE || 'https://storage.googleapis.com/mediapipe-models';
const POSE_URL = window.ALPHA_MODEL_BASE ? `${MODEL_BASE}/pose_landmarker_lite.task`
  : `${MODEL_BASE}/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task`;
const OBJ_URL = window.ALPHA_MODEL_BASE ? `${MODEL_BASE}/efficientdet_lite0.tflite`
  : `${MODEL_BASE}/object_detector/efficientdet_lite0/float16/1/efficientdet_lite0.tflite`;

// Privacy: MediaPipe posts usage metrics to Google. Drop them.
(() => {
  const BLOCK = 'odml.pa.googleapis.com';
  const of = window.fetch.bind(window);
  window.fetch = (u, o) => (String(u && u.url || u).includes(BLOCK) ? Promise.resolve(new Response(null, { status: 204 })) : of(u, o));
  const oo = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (m, u, ...r) { if (String(u).includes(BLOCK)) { u = 'data:,'; m = 'GET'; } return oo.call(this, m, u, ...r); };
  if (navigator.sendBeacon) { const ob = navigator.sendBeacon.bind(navigator); navigator.sendBeacon = (u, d) => (String(u).includes(BLOCK) ? true : ob(u, d)); }
})();

export const FOOD = new Set(['banana', 'apple', 'sandwich', 'orange', 'broccoli', 'carrot', 'hot dog', 'pizza', 'donut', 'cake', 'cup', 'bowl', 'wine glass', 'bottle', 'dining table']);
const PETS = new Set(['cat', 'dog', 'bird', 'horse', 'sheep', 'cow']);
const STREET = new Set(['car', 'bus', 'truck', 'motorcycle', 'bicycle', 'traffic light', 'stop sign']);
const IGNORE = new Set(['person', 'dining table', 'chair', 'potted plant', 'bench']);

// Portrait-orientation horizontal field of view of the main (1x) camera, degrees.
export const HFOV_1X = 56.8;

export class Vision {
  constructor() {
    this.cv = document.createElement('canvas');
    this.cv.width = 360; this.cv.height = 480;
    this.ctx = this.cv.getContext('2d', { willReadFrequently: true });
    this.sm = document.createElement('canvas');
    this.sm.width = 48; this.sm.height = 64;
    this.smx = this.sm.getContext('2d', { willReadFrequently: true });
    this.pose = null; this.obj = null; this.ready = false; this.n = 0;
    this.person = null; this.people = 0; this.objects = []; this.stats = null; this.edges = [];
    this.lastTs = 0; this.fovScale = 1;
  }

  async init(onProgress) {
    const fs = await FilesetResolver.forVisionTasks(new URL('../vendor/mediapipe/wasm', import.meta.url).href);
    this.fs = fs;
    onProgress && onProgress('Loading body tracking');
    const mk = async (Cls, opts) => {
      try { return await Cls.createFromOptions(fs, { ...opts, baseOptions: { ...opts.baseOptions, delegate: 'GPU' } }); }
      catch (e) { return await Cls.createFromOptions(fs, { ...opts, baseOptions: { ...opts.baseOptions, delegate: 'CPU' } }); }
    };
    this.pose = await mk(PoseLandmarker, { baseOptions: { modelAssetPath: POSE_URL }, runningMode: 'VIDEO', numPoses: 3, minPoseDetectionConfidence: 0.5, minTrackingConfidence: 0.5 });
    onProgress && onProgress('Loading object recognition');
    try {
      this.obj = await mk(ObjectDetector, { baseOptions: { modelAssetPath: OBJ_URL }, runningMode: 'VIDEO', scoreThreshold: 0.35, maxResults: 6 });
    } catch (e) { console.warn('object detector unavailable', e); }
    this.ready = true;
  }

  // Draw the current camera frame (rotated, mirrored, cropped to the 3:4 frame) into the work canvas.
  grab(video, g, c = this.ctx, W = this.cv.width) {
    const { rot, mirror, rw, rh, frame } = g;
    const vw = video.videoWidth, vh = video.videoHeight;
    c.setTransform(1, 0, 0, 1, 0, 0);
    const s = W / (frame.w * rw);
    c.scale(s, s);
    c.translate(-frame.x * rw, -frame.y * rh);
    if (mirror) { c.translate(rw, 0); c.scale(-1, 1); }
    if (rot === 90) c.transform(0, 1, -1, 0, vh, 0);
    else if (rot === 270) c.transform(0, -1, 1, 0, 0, vw);
    else if (rot === 180) c.transform(-1, 0, 0, -1, vw, vh);
    c.drawImage(video, 0, 0);
    c.setTransform(1, 0, 0, 1, 0, 0);
    return this.cv;
  }

  update(video, g) {
    if (!video.videoWidth) return;
    this.grab(video, g);
    this.n++;
    let ts = performance.now();
    if (ts <= this.lastTs) ts = this.lastTs + 1;
    this.lastTs = ts;
    if (this.ready && this.pose) {
      try { this.person = this.readPose(this.pose.detectForVideo(this.cv, ts)); } catch (e) { /* skip frame */ }
    }
    if (this.ready && this.obj && this.n % 3 === 0) {
      try { this.objects = this.readObjects(this.obj.detectForVideo(this.cv, ts + 0.5)); } catch (e) { /* skip */ }
    }
    if (this.n % 6 === 1) this.readStats();
    this.updateCategory();
  }

  // Majority vote over the last 15 frames (~1 s) keeps the label steady.
  updateCategory() {
    if (!this.ready) return;
    const h = (this._hist = this._hist || []);
    h.push(this.rawCategory());
    if (h.length > 15) h.shift();
    const count = {};
    for (const c of h) count[c] = (count[c] || 0) + 1;
    let best = this._cat, n = this._cat ? count[this._cat] || 0 : 0;
    for (const [c, k] of Object.entries(count)) if (k > n) { best = c; n = k; }
    this._cat = best;
  }

  readPose(res) {
    const all = (res && res.landmarks) || [];
    this.people = 0;
    let best = null;
    for (const lm of all) {
      const p = analysePerson(lm, this.fovScale);
      if (!p) continue;
      this.people++;
      if (!best || p.box.h * p.box.w > best.box.h * best.box.w) best = p;
    }
    if (best && this.person) {
      // light smoothing of the main box to keep guidance steady
      const a = 0.45, b = this.person.box, n = best.box;
      best.box = { x: b.x + (n.x - b.x) * a, y: b.y + (n.y - b.y) * a, w: b.w + (n.w - b.w) * a, h: b.h + (n.h - b.h) * a };
      best.cx = best.box.x + best.box.w / 2; best.cy = best.box.y + best.box.h / 2;
      if (this.person.dist && best.dist) best.dist = this.person.dist + (best.dist - this.person.dist) * 0.3;
    }
    return best;
  }

  readObjects(res) {
    const W = this.cv.width, H = this.cv.height;
    return ((res && res.detections) || []).map((d) => {
      const b = d.boundingBox, cat = d.categories[0];
      return { label: cat.categoryName, score: cat.score, box: { x: b.originX / W, y: b.originY / H, w: b.width / W, h: b.height / H } };
    });
  }

  readStats() {
    const W = 48, H = 64;
    this.smx.drawImage(this.cv, 0, 0, W, H);
    const d = this.smx.getImageData(0, 0, W, H).data;
    const lum = new Float32Array(W * H);
    let sl = 0, sw = 0, ss = 0, sg = 0, topL = 0, topB = 0, topTex = 0, n = W * H, hist = new Uint32Array(64);
    for (let i = 0; i < n; i++) {
      const r = d[i * 4] / 255, g = d[i * 4 + 1] / 255, b = d[i * 4 + 2] / 255;
      const L = 0.2126 * r + 0.7152 * g + 0.0722 * b;
      lum[i] = L; sl += L; sw += r - b; sg += g - (r + b) / 2;
      ss += Math.max(r, g, b) - Math.min(r, g, b);
      hist[Math.min(63, (L * 64) | 0)]++;
      if (i < W * 16) { topL += L; topB += b - r; }
    }
    const pct = (q) => { let acc = 0; for (let k = 0; k < 64; k++) { acc += hist[k]; if (acc >= q * n) return k / 63; } return 1; };
    const pts = [];
    let edgeSum = 0;
    for (let y = 1; y < H - 1; y++) for (let x = 1; x < W - 1; x++) {
      const i = y * W + x;
      const gx = lum[i + 1] - lum[i - 1], gy = lum[i + W] - lum[i - W];
      const m = Math.abs(gx) + Math.abs(gy);
      edgeSum += m;
      if (y < 16) topTex += m;
      pts.push([m, x, y]);
    }
    pts.sort((a, b) => b[0] - a[0]);
    this.edges = pts.slice(0, 150).map(([, x, y]) => [(x + Math.random() - 0.5) / W, (y + Math.random() - 0.5) / H]);
    const topN = W * 16;
    const skyTop = (topL / topN > 0.55 ? 0.5 : 0) + (topB / topN > 0.02 ? 0.3 : 0) + (topTex / topN < 0.06 ? 0.2 : 0);
    this.stats = {
      luma: sl / n, contrast: pct(0.95) - pct(0.05), warmth: sw / n, sat: ss / n, green: sg / n,
      skyTop, edges: edgeSum / n,
    };
  }

  // Analyse a still photo (canvas) without disturbing the live state. Returns a Vision-like snapshot.
  async analyse(canvas) {
    const v = Object.create(Vision.prototype);
    Object.assign(v, {
      cv: canvas, ctx: canvas.getContext('2d', { willReadFrequently: true }), sm: this.sm, smx: this.smx,
      pose: this.pose, obj: this.obj, ready: this.ready, n: 0, person: null, people: 0, objects: [],
      stats: null, edges: [], fovScale: 1, lastTs: this.lastTs,
    });
    if (this.ready && this.fs) {
      // stills need IMAGE-mode models: the VIDEO-mode tracker gets confused by a sudden new picture
      try {
        if (!this.poseImg) {
          const opts = { baseOptions: { modelAssetPath: POSE_URL }, runningMode: 'IMAGE', numPoses: 3, minPoseDetectionConfidence: 0.4 };
          try { this.poseImg = await PoseLandmarker.createFromOptions(this.fs, { ...opts, baseOptions: { ...opts.baseOptions, delegate: 'GPU' } }); }
          catch { this.poseImg = await PoseLandmarker.createFromOptions(this.fs, { ...opts, baseOptions: { ...opts.baseOptions, delegate: 'CPU' } }); }
        }
        v.person = v.readPose(this.poseImg.detect(canvas));
      } catch (e) { console.warn('photo pose failed', e); }
      if (this.obj) {
        try { this.lastTs += 5; v.objects = v.readObjects(this.obj.detectForVideo(canvas, this.lastTs)); } catch (e) { console.warn('photo objects failed', e); }
      }
    }
    v.readStats();
    v._cat = v.rawCategory();
    return v;
  }

  // Stable scene category: a new category must persist ~0.7 s (10 frames) before it replaces the old one.
  category() { return this._cat || this.rawCategory(); }

  // Coarse scene category from detections and stats.
  rawCategory() {
    const p = this.person, s = this.stats || { luma: 0.5, skyTop: 0, edges: 0.1 };
    if (p && (p.box.h > 0.16 || p.shot === 'face')) return 'portrait';
    const big = (o) => o.box.w * o.box.h;
    const objs = this.objects.filter((o) => o.score > 0.4);
    if (objs.some((o) => PETS.has(o.label) && big(o) > 0.03)) return 'pet';
    const food = objs.filter((o) => FOOD.has(o.label) && o.label !== 'dining table');
    if (food.length && food.some((o) => big(o) > 0.025)) return 'food';
    if (objs.filter((o) => STREET.has(o.label)).length >= 2 || (p && p.box.h < 0.16)) return 'street';
    if (s.skyTop >= 0.7) return s.edges > 0.16 ? 'architecture' : 'landscape';
    if (s.luma < 0.4) return 'interior';
    if (s.edges > 0.18) return 'architecture';
    return 'scene';
  }

  // Main subject box for guidance (person > pet/food/object > none).
  mainSubject() {
    if (this.person) return { kind: 'person', box: this.person.box, label: 'person' };
    const objs = this.objects.filter((o) => o.score > 0.4 && !IGNORE.has(o.label));
    if (!objs.length) return null;
    objs.sort((a, b) => b.box.w * b.box.h * b.score - a.box.w * a.box.h * a.score);
    return { kind: 'object', box: objs[0].box, label: objs[0].label };
  }

  summary() {
    const p = this.person;
    return {
      category: this.category(),
      people: this.people,
      person: p ? { box: round(p.box), shot: p.shot, facing: p.facing, distance_m: p.dist ? +p.dist.toFixed(1) : null } : null,
      objects: this.objects.filter((o) => o.score > 0.4).slice(0, 6).map((o) => ({ label: o.label, box: round(o.box) })),
      light: this.stats ? {
        brightness: +this.stats.luma.toFixed(2), contrast: +this.stats.contrast.toFixed(2),
        warmth: +this.stats.warmth.toFixed(3), saturation: +this.stats.sat.toFixed(2),
      } : null,
    };
  }
}

function round(b) { return { x: +b.x.toFixed(3), y: +b.y.toFixed(3), w: +b.w.toFixed(3), h: +b.h.toFixed(3) }; }

function analysePerson(lm, fovScale) {
  const ok = (i) => lm[i] && (lm[i].visibility ?? 1) > 0.55 && lm[i].x > -0.02 && lm[i].x < 1.02 && lm[i].y > -0.02 && lm[i].y < 1.02;
  const vis = [];
  for (let i = 0; i < 33; i++) if (ok(i)) vis.push(lm[i]);
  if (vis.length < 5 || !(ok(0) || ok(11) || ok(12))) return null;
  const mid = (a, b) => ({ x: (lm[a].x + lm[b].x) / 2, y: (lm[a].y + lm[b].y) / 2 });
  let x0 = 1, x1 = 0, y0 = 1, y1 = 0;
  for (const p of vis) { x0 = Math.min(x0, p.x); x1 = Math.max(x1, p.x); y0 = Math.min(y0, p.y); y1 = Math.max(y1, p.y); }
  const shoulders = ok(11) && ok(12);
  const sm = shoulders ? mid(11, 12) : null;
  if (ok(0) && sm) y0 = Math.min(y0, lm[0].y - 0.75 * Math.max(0.02, sm.y - lm[0].y));
  else if (ok(0)) y0 = Math.min(y0, lm[0].y - 0.06);
  const feet = ok(27) || ok(28) || ok(31) || ok(32);
  if (feet) y1 += 0.015;
  const padX = (x1 - x0) * 0.12 + 0.01;
  x0 -= padX; x1 += padX;
  x0 = Math.max(0, x0); x1 = Math.min(1, x1); y0 = Math.max(0, y0); y1 = Math.min(1, y1);
  const shot = feet ? 'full_body' : (ok(25) || ok(26)) ? 'three_quarter' : (ok(23) || ok(24)) ? 'half_body' : shoulders ? 'close_up' : 'face';
  let facing = 'front';
  if (ok(0) && sm) {
    const sw = Math.abs(lm[11].x - lm[12].x) + 1e-3;
    const off = (lm[0].x - sm.x) / sw;
    if (off > 0.18) facing = 'right'; else if (off < -0.18) facing = 'left';
  }
  // distance estimate (frame-width units; pixels are square so y is scaled by 4/3)
  const f = 0.5 / Math.tan((HFOV_1X * fovScale * Math.PI) / 360);
  const len = (a, b) => Math.hypot(a.x - b.x, (a.y - b.y) * 4 / 3);
  let dist = null;
  if (sm && ok(23) && ok(24)) dist = 0.5 * f / Math.max(0.01, len(sm, mid(23, 24)));
  else if (shoulders && facing === 'front') dist = 0.37 * f / Math.max(0.01, len(lm[11], lm[12]));
  else if (ok(2) && ok(5)) dist = 0.063 * f / Math.max(0.004, len(lm[2], lm[5]));
  const box = { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };
  return { box, cx: box.x + box.w / 2, cy: box.y + box.h / 2, shot, facing, dist, feet, nose: ok(0) ? { x: lm[0].x, y: lm[0].y } : null };
}
