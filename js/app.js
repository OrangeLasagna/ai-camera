import { Renderer, frameGeom } from './gl.js';
import { FILTERS, FAMILIES, byId, pickFilter } from './filters.js';
import { Vision, HFOV_1X } from './vision.js';
import { settings, spend, canSpend, planWithClaude, planOnDevice, testKey } from './coach.js';
const NUM = ['①', '②', '③', '④'];
import { addShot, listShots, delShot } from './gallery.js';

const $ = (id) => document.getElementById(id);
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const RAD = Math.PI / 180;
const video = $('video');
const vf = $('vf');

const S = {
  stream: null, facing: 'environment', deviceId: null, lens: 'wide', ultra: null, fovScale: 1,
  geom: null, view: { cx: 0.5, cy: 0.5, k: 1 }, viewT: { cx: 0.5, cy: 0.5, k: 1 }, userK: 1,
  filterId: 'clean_natural', amount: 1, fam: 'all', pick: null, lastPick: 0,
  mode: 'live', plan: null, opt: null, snap: null, guide: null, locked: false,
  R: null, pitch: 0, roll: 0, lastVision: 0, res: null, started: false, abort: null,
};

let view, cap, thumbR, resR;
let rafOn = false;
let newFrame = true;
const hasRVFC = 'requestVideoFrameCallback' in HTMLVideoElement.prototype;
if (hasRVFC) {
  const onVF = () => { newFrame = true; video.requestVideoFrameCallback(onVF); };
  video.requestVideoFrameCallback(onVF);
}
const capCanvas = document.createElement('canvas');
const thumbCanvas = document.createElement('canvas');
thumbCanvas.width = 240; thumbCanvas.height = 320;
const vision = new Vision();
window.__alpha = { S, vision }; // for debugging

// ---------------- boot ----------------
function initRenderers() {
  if (view) return;
  view = new Renderer($('view'));
  cap = new Renderer(capCanvas, { preserve: true });
  thumbR = new Renderer(thumbCanvas, { preserve: true });
  resR = new Renderer($('resView'), { preserve: true });
}

async function requestMotion() {
  try {
    if (window.DeviceOrientationEvent && typeof DeviceOrientationEvent.requestPermission === 'function') {
      await DeviceOrientationEvent.requestPermission();
    }
  } catch { /* denied or not in a gesture */ }
}

window.addEventListener('deviceorientation', (e) => {
  if (e.alpha === null || e.beta === null) return;
  const R = rotMatrix(e.alpha, e.beta, e.gamma || 0);
  S.R = R;
  S.pitch = Math.asin(clamp(-R[2][2], -1, 1)) / RAD;
  S.roll = Math.atan2(R[2][0], R[2][1]) / RAD;
});

$('startBtn').addEventListener('click', async () => {
  $('startErr').hidden = true;
  unlockAudio();
  await requestMotion();
  try {
    initRenderers();
    await startCamera();
    try { localStorage.setItem('alpha.started', '1'); } catch { /* ignore */ }
    enterCamera();
  } catch (e) {
    $('startErr').hidden = false;
    $('startErr').textContent = cameraError(e);
  }
});

function cameraError(e) {
  if (e && e.name === 'NotAllowedError') return 'Camera access was blocked. Allow it in Settings › Safari › Camera (or for this Home Screen app), then try again.';
  if (e && e.name === 'NotFoundError') return 'No camera was found.';
  if (!navigator.mediaDevices) return 'Camera needs a secure (https) page. Open the app from its GitHub Pages link.';
  return `Could not open the camera (${(e && e.message) || e}). Close the app fully and reopen it.`;
}

function enterCamera() {
  $('start').hidden = true;
  $('cam').hidden = false;
  S.started = true;
  sizeCanvases();
  buildFamilies(); buildChips();
  updateFilterUI();
  loadLastThumb();
  if (!vision.ready && !vision.loading) {
    vision.loading = true;
    showLoading('Loading Alpha’s eyes');
    vision.init((t) => showLoading(t)).then(() => { hideLoading(); setStatus(''); })
      .catch((e) => { hideLoading(); console.warn(e); toast('On-device tracking could not load (no signal?). Alpha will still plan shots with Claude.'); })
      .finally(() => { vision.loading = false; });
  }
  if (!rafOn) { rafOn = true; requestAnimationFrame(frame); }
}

// auto-start when permission was given before
(async () => {
  let was = false;
  try { was = localStorage.getItem('alpha.started') === '1'; } catch { /* ignore */ }
  if (!was || !navigator.mediaDevices) return;
  try {
    initRenderers();
    await startCamera();
    enterCamera();
  } catch { /* stay on start screen */ }
})();

// ---------------- camera ----------------
async function startCamera() {
  stopCamera();
  const [rw, rh] = { smooth: [1280, 960], std: [1920, 1440], max: [4032, 3024] }[settings.res] || [1280, 960];
  const v = { width: { ideal: rw }, height: { ideal: rh }, frameRate: { ideal: 30 } };
  if (S.deviceId) v.deviceId = { exact: S.deviceId }; else v.facingMode = S.facing;
  S.stream = await navigator.mediaDevices.getUserMedia({ video: v, audio: false });
  video.srcObject = S.stream;
  await video.play().catch(() => {});
  for (let i = 0; i < 50 && !video.videoWidth; i++) await sleep(50);
  try {
    const devs = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === 'videoinput');
    S.ultra = devs.find((d) => /ultra/i.test(d.label)) || null;
  } catch { S.ultra = null; }
  buildZoom();
  const st = S.stream.getVideoTracks()[0]?.getSettings?.() || {};
  $('camInfo').textContent = `Camera: ${video.videoWidth} × ${video.videoHeight}${st.frameRate ? ` @ ${Math.round(st.frameRate)} fps` : ''} · ${S.lens === 'ultra' ? 'ultra wide' : S.facing === 'user' ? 'front' : 'main'} lens`;
}

function stopCamera() {
  if (S.stream) S.stream.getTracks().forEach((t) => t.stop());
  S.stream = null;
}

document.addEventListener('visibilitychange', async () => {
  if (!S.started) return;
  if (document.hidden) stopCamera();
  else if (!S.stream && !$('cam').hidden) { try { await startCamera(); } catch (e) { toast(cameraError(e)); } }
});

$('flipBtn').addEventListener('click', async () => {
  S.facing = S.facing === 'user' ? 'environment' : 'user';
  S.deviceId = null; S.lens = 'wide'; S.fovScale = 1;
  if (S.mode !== 'live') exitCoach();
  try { await startCamera(); } catch (e) { toast(cameraError(e)); }
});

function computeRot() {
  const o = settings.orient;
  if (o === 'right') return 90;
  if (o === 'left') return 270;
  if (o === 'off') return 0;
  return video.videoWidth > video.videoHeight ? 90 : 0; // iOS 26 Home Screen bug: landscape stream in portrait
}

// ---------------- zoom ----------------
function buildZoom() {
  const z = $('zoom');
  const vals = [];
  if (S.ultra && S.facing === 'environment') vals.push(0.5);
  vals.push(1, 1.5, 2, 3);
  z.innerHTML = vals.map((v) => `<button data-z="${v}">${v === 0.5 ? '.5' : v}${v === zoomNow() ? '×' : ''}</button>`).join('');
  z.querySelectorAll('button').forEach((b) => b.addEventListener('click', () => setZoom(+b.dataset.z)));
  markZoom();
}
function zoomNow() { return S.lens === 'ultra' ? 0.5 : Math.round((1 / S.view.k) * 10) / 10; }
function markZoom() {
  const now = S.lens === 'ultra' ? 0.5 : 1 / S.viewT.k;
  $('zoom').querySelectorAll('button').forEach((b) => {
    const v = +b.dataset.z;
    const on = S.lens === 'ultra' ? v === 0.5 : v !== 0.5 && Math.abs(v - now) < 0.13;
    b.classList.toggle('on', on);
    b.textContent = (v === 0.5 ? '.5' : v) + (on ? '×' : '');
  });
  if (S.mode === 'guide' && S.lens !== 'ultra') {
    const on = [...$('zoom').querySelectorAll('button.on')];
    if (!on.length) {
      const b = [...$('zoom').querySelectorAll('button')].reduce((a, x) => Math.abs(+x.dataset.z - now) < Math.abs(+a.dataset.z - now) ? x : a);
      b.classList.add('on'); b.textContent = `${now.toFixed(1)}×`;
    }
  }
}
async function setZoom(z) {
  if (S.mode === 'guide') return; // coach controls zoom
  if (z === 0.5) {
    if (!S.ultra) return;
    S.deviceId = S.ultra.deviceId; S.lens = 'ultra'; S.fovScale = 1.58; S.userK = 1;
  } else {
    if (S.lens === 'ultra') { S.deviceId = null; S.lens = 'wide'; S.fovScale = 1; try { await startCamera(); } catch (e) { toast(cameraError(e)); } }
    S.userK = 1 / z;
    S.viewT = { cx: 0.5, cy: 0.5, k: S.userK };
    markZoom();
    return;
  }
  S.viewT = { cx: 0.5, cy: 0.5, k: 1 };
  try { await startCamera(); } catch (e) { toast(cameraError(e)); }
  markZoom();
}

// pinch to zoom
let pinch = null;
vf.addEventListener('touchstart', (e) => {
  if (e.touches.length === 2 && S.mode !== 'guide' && S.lens !== 'ultra') {
    pinch = { d: dist2(e.touches), k: S.userK };
  }
}, { passive: true });
vf.addEventListener('touchmove', (e) => {
  if (pinch && e.touches.length === 2) {
    S.userK = clamp(pinch.k * (pinch.d / dist2(e.touches)), 1 / 3, 1);
    S.viewT = { cx: 0.5, cy: 0.5, k: S.userK };
    markZoom();
  }
}, { passive: true });
vf.addEventListener('touchend', () => { pinch = null; });
const dist2 = (t) => Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY);

// ---------------- render loop ----------------
function sizeCanvases() {
  const r = vf.getBoundingClientRect();
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  for (const c of [$('view'), $('ov')]) { c.width = Math.round(r.width * dpr); c.height = Math.round(r.height * dpr); }
}
window.addEventListener('resize', () => { sizeCanvases(); if (!$('result').hidden) layoutResult(); });

function cropRect(v) {
  const k = clamp(v.k, 1 / 3, 1);
  return { x: clamp(v.cx - k / 2, 0, 1 - k), y: clamp(v.cy - k / 2, 0, 1 - k), w: k, h: k };
}

function frame(t) {
  requestAnimationFrame(frame);
  if ($('cam').hidden || !video.videoWidth || video.readyState < 2) return;
  const rot = computeRot();
  const fg = frameGeom(video.videoWidth, video.videoHeight, rot);
  S.geom = { ...fg, rot, mirror: S.facing === 'user' };
  vision.fovScale = S.fovScale;
  if (t - S.lastVision > 66) { vision.update(video, S.geom); S.lastVision = t; }
  tick(t);
  const a = 0.2;
  const moving = Math.abs(S.viewT.cx - S.view.cx) + Math.abs(S.viewT.cy - S.view.cy) + Math.abs(S.viewT.k - S.view.k) > 1e-4;
  S.view.cx += (S.viewT.cx - S.view.cx) * a;
  S.view.cy += (S.viewT.cy - S.view.cy) * a;
  S.view.k += (S.viewT.k - S.view.k) * a;
  // only re-upload the camera image when a new video frame has arrived (or the view is animating)
  if (hasRVFC && !newFrame && !moving && !S.forceDraw) { drawOverlay(t); return; }
  newFrame = false; S.forceDraw = false;
  try {
    view.draw(video, video.videoWidth, video.videoHeight, { rot, mirror: S.geom.mirror, frame: fg.frame, crop: cropRect(S.view) },
      byId(S.filterId).params, S.amount, Math.floor(t / 90) % 50);
  } catch (e) { console.warn(e); }
  drawOverlay(t);
}

function tick(t) {
  if (S.mode === 'live' && t - S.lastPick > 2000 && vision.stats) {
    S.lastPick = t;
    const p = pickFilter(vision.category(), vision.stats);
    if (p.id !== S.pick) { S.pick = p.id; markPick(); }
    const cat = vision.category();
    setStatus(vision.ready ? `Alpha sees: ${catName(cat)}` : '');
  }
  if (S.mode !== 'live' && t - (S.lastStat || 0) > 1000) {
    S.lastStat = t;
    setStatus(S.mode === 'guide' ? (S.locked ? 'Locked in: tap the shutter' : 'Line up the crosshair with the ring') : S.mode === 'scan' ? 'Alpha is thinking…' : 'Alpha coach');
  }
  if (S.mode === 'distance') tickDistance(t);
  if (S.mode === 'guide') tickGuide(t);
}

const catName = (c) => ({ portrait: 'portrait', food: 'food', landscape: 'landscape', architecture: 'architecture', street: 'street', pet: 'pet', interior: 'interior', object: 'object', scene: 'scene' }[c] || 'scene');

// ---------------- overlay ----------------
function drawOverlay(t) {
  const c = $('ov'), x = c.getContext('2d');
  const W = c.width, H = c.height, dpr = W / vf.clientWidth;
  x.clearRect(0, 0, W, H);
  const cr = cropRect(S.view);
  const toS = (px, py) => [(px - cr.x) / cr.w * W, (py - cr.y) / cr.h * H];

  if (settings.grid && S.mode !== 'scan') {
    x.strokeStyle = 'rgba(255,255,255,.28)'; x.lineWidth = 1 * dpr;
    x.beginPath();
    for (const f of [1 / 3, 2 / 3]) { x.moveTo(W * f, 0); x.lineTo(W * f, H); x.moveTo(0, H * f); x.lineTo(W, H * f); }
    x.stroke();
    if (S.R && Math.abs(S.pitch) < 35) {
      const r = S.roll * RAD, L = W * 0.16, lv = Math.abs(S.roll) < 1.2;
      x.strokeStyle = lv ? '#ffd43b' : 'rgba(255,255,255,.85)'; x.lineWidth = 2 * dpr;
      x.beginPath(); x.moveTo(W / 2 - Math.cos(r) * L, H / 2 - Math.sin(r) * L); x.lineTo(W / 2 + Math.cos(r) * L, H / 2 + Math.sin(r) * L); x.stroke();
    }
  }

  if (S.mode === 'distance') {
    const sub = vision.mainSubject();
    if (sub) {
      const b = sub.box;
      const [x0, y0] = toS(b.x, b.y), [x1, y1] = toS(b.x + b.w, b.y + b.h);
      brackets(x, x0, y0, x1, y1, '#ffd43b', dpr);
      pill(x, (x0 + x1) / 2, Math.max(16 * dpr, y0 - 14 * dpr), sub.kind === 'person' ? 'Subject' : niceLabel(sub.label), dpr);
    }
  }

  if (S.mode === 'scan' && S.snap) {
    for (let i = 0; i < S.snap.edges.length; i++) {
      const [ex, ey] = S.snap.edges[i];
      const ph = (Math.sin(t / 260 + i * 1.7) + 1) / 2;
      if (ph < 0.35) continue;
      const [sx, sy] = toS(ex, ey);
      x.fillStyle = i % 3 ? `rgba(255,255,255,${ph})` : `rgba(127,227,255,${ph})`;
      x.beginPath(); x.arc(sx, sy, (1.5 + ph * 1.6) * dpr, 0, 7); x.fill();
    }
  }

  if (S.mode === 'options' && S.plan) {
    const o = S.plan.options[S.plan.best];
    if (o) drawTargetRect(x, toS, o.crop, dpr, 0.9);
  }

  if (S.mode === 'guide' && S.guide && S.guide.target) {
    const g = S.guide, T = g.target;
    if (g.phase === 'show') {
      drawTargetRect(x, toS, T, dpr, 1);
    } else {
      const cx = W / 2, cy = H / 2;
      let rx = cx + g.rem.x * W, ry = cy + g.rem.y * H;
      const m = 34 * dpr;
      const off = rx < m || rx > W - m || ry < m || ry > H - m;
      rx = clamp(rx, m, W - m); ry = clamp(ry, m, H - m);
      if (!S.locked) {
        x.setLineDash([4 * dpr, 6 * dpr]); x.strokeStyle = 'rgba(255,255,255,.5)'; x.lineWidth = 1.5 * dpr;
        x.beginPath(); x.moveTo(cx, cy); x.lineTo(rx, ry); x.stroke(); x.setLineDash([]);
      }
      const grd = x.createLinearGradient(rx - 26 * dpr, ry - 26 * dpr, rx + 26 * dpr, ry + 26 * dpr);
      grd.addColorStop(0, '#7fe3ff'); grd.addColorStop(0.5, '#ffb3e6'); grd.addColorStop(1, '#fff3a8');
      x.strokeStyle = grd; x.lineWidth = 4 * dpr;
      x.beginPath(); x.arc(rx, ry, (S.locked ? 30 : 24) * dpr, 0, 7); x.stroke();
      if (off) {
        const ang = Math.atan2(ry - cy, rx - cx);
        x.fillStyle = '#fff';
        x.beginPath();
        x.moveTo(rx + Math.cos(ang) * 34 * dpr, ry + Math.sin(ang) * 34 * dpr);
        x.lineTo(rx + Math.cos(ang + 2.6) * 12 * dpr + Math.cos(ang) * 34 * dpr, ry + Math.sin(ang + 2.6) * 12 * dpr + Math.sin(ang) * 34 * dpr);
        x.lineTo(rx + Math.cos(ang - 2.6) * 12 * dpr + Math.cos(ang) * 34 * dpr, ry + Math.sin(ang - 2.6) * 12 * dpr + Math.sin(ang) * 34 * dpr);
        x.fill();
      }
      x.strokeStyle = S.locked ? '#9dffcf' : 'rgba(255,255,255,.9)'; x.lineWidth = 2 * dpr;
      x.beginPath(); x.arc(cx, cy, 15 * dpr, 0, 7); x.stroke();
      x.lineWidth = 2.5 * dpr;
      const s = 9 * dpr;
      x.beginPath(); x.moveTo(cx - s, cy); x.lineTo(cx + s, cy); x.moveTo(cx, cy - s); x.lineTo(cx, cy + s); x.stroke();
      const hint = tiltHint();
      if (hint) pill(x, W / 2, H - 70 * dpr, hint, dpr, 'rgba(0,0,0,.6)', '#fff');
    }
  }
}

function drawTargetRect(x, toS, crop, dpr, alpha) {
  const r = cropRect(crop);
  const [x0, y0] = toS(r.x, r.y), [x1, y1] = toS(r.x + r.w, r.y + r.h);
  x.save();
  x.globalAlpha = alpha;
  x.fillStyle = 'rgba(0,0,0,.35)';
  x.beginPath(); x.rect(0, 0, x.canvas.width, x.canvas.height); x.roundRect ? x.roundRect(x0, y0, x1 - x0, y1 - y0, 14 * dpr) : x.rect(x0, y0, x1 - x0, y1 - y0); x.fill('evenodd');
  const grd = x.createLinearGradient(x0, y0, x1, y1);
  grd.addColorStop(0, '#7fe3ff'); grd.addColorStop(0.5, '#ffb3e6'); grd.addColorStop(1, '#fff3a8');
  x.strokeStyle = grd; x.lineWidth = 3 * dpr;
  x.beginPath(); x.roundRect ? x.roundRect(x0, y0, x1 - x0, y1 - y0, 14 * dpr) : x.rect(x0, y0, x1 - x0, y1 - y0); x.stroke();
  x.restore();
}

function brackets(x, x0, y0, x1, y1, col, dpr) {
  const L = Math.min(22 * dpr, (x1 - x0) / 3, (y1 - y0) / 3);
  x.strokeStyle = col; x.lineWidth = 3 * dpr; x.lineCap = 'round';
  x.beginPath();
  x.moveTo(x0, y0 + L); x.lineTo(x0, y0); x.lineTo(x0 + L, y0);
  x.moveTo(x1 - L, y0); x.lineTo(x1, y0); x.lineTo(x1, y0 + L);
  x.moveTo(x1, y1 - L); x.lineTo(x1, y1); x.lineTo(x1 - L, y1);
  x.moveTo(x0 + L, y1); x.lineTo(x0, y1); x.lineTo(x0, y1 - L);
  x.stroke();
}

function pill(x, cx, cy, text, dpr, bg = '#ffd43b', fg = '#2b2100') {
  x.font = `700 ${12 * dpr}px -apple-system, sans-serif`;
  const w = x.measureText(text).width + 18 * dpr, h = 22 * dpr;
  const l = clamp(cx - w / 2, 4 * dpr, x.canvas.width - w - 4 * dpr);
  x.fillStyle = bg;
  x.beginPath(); x.roundRect ? x.roundRect(l, cy - h / 2, w, h, h / 2) : x.rect(l, cy - h / 2, w, h); x.fill();
  x.fillStyle = fg; x.textBaseline = 'middle';
  x.fillText(text, l + 9 * dpr, cy + 0.5 * dpr);
}

const niceLabel = (l) => (l || 'Subject').replace(/^\w/, (m) => m.toUpperCase());

// ---------------- Alpha coach flow ----------------
$('alphaBtn').addEventListener('click', async () => {
  unlockAudio();
  if (S.mode !== 'live') { exitCoach(); return; }
  if (!S.R) await requestMotion();
  startCoach();
});

function startCoach() {
  if (S.lens === 'ultra') { S.deviceId = null; S.lens = 'wide'; S.fovScale = 1; startCamera().catch(() => {}); }
  S.mode = 'distance';
  S.autoStarted = false; S.holdSince = 0; S.distHist = [];
  S.viewT = { cx: 0.5, cy: 0.5, k: 1 };
  $('alphaBtn').classList.add('on'); $('alphaLbl').textContent = 'Exit';
  $('strip').hidden = true;
  buildDistanceCard();
  markZoom();
}

function exitCoach() {
  if (S.abort) { S.abort.abort(); S.abort = null; }
  S.mode = 'live'; S.plan = null; S.opt = null; S.guide = null;
  unlock(true);
  $('card').hidden = true; $('sheet').hidden = true; $('switchPlan').hidden = true; hideToast();
  $('alphaBtn').classList.remove('on'); $('alphaLbl').textContent = 'Coach';
  S.viewT = { cx: 0.5, cy: 0.5, k: S.userK };
  markZoom(); setStatus('');
}

let cardEls = null;
function buildDistanceCard() {
  const c = $('card');
  c.innerHTML = `<div class="head"><div class="ava sm"><span>α</span></div><div class="t"><span class="who">Alpha</span><b id="cT">Looking for your subject…</b><small id="cS">Point the camera at what you want to shoot.</small></div><span id="cTag" class="tag info" hidden></span></div>
  <div class="meter" id="cM" hidden><div class="lbls"><div><b>Closest</b>subject stands out</div><div><b>Farthest</b>more of the scene</div></div><div class="track"><div class="band" id="cBand"></div><div class="mk" id="cMk"></div></div></div>
  <div class="acts"><button class="btn primary" id="cGo">Start composing</button><button class="link" id="cSkip" hidden>Can’t step back? Compose as is</button></div>`;
  c.hidden = false;
  cardEls = { T: $('cT'), Sub: $('cS'), Tag: $('cTag'), M: $('cM'), Band: $('cBand'), Mk: $('cMk'), Skip: $('cSkip') };
  $('cGo').addEventListener('click', startScan);
  $('cSkip').addEventListener('click', startScan);
  const lo = 0.8, hi = 5, a = 1.6, b = 3.5;
  cardEls.Band.style.left = `${(a - lo) / (hi - lo) * 100}%`;
  cardEls.Band.style.width = `${(b - a) / (hi - lo) * 100}%`;
  S.lastCard = 0;
}

function tickDistance(t) {
  if (t - (S.lastCard || 0) < 300 || !cardEls) return;
  S.lastCard = t;
  const p = vision.person, cat = vision.category();
  const E = cardEls;
  const tag = (cls, txt) => { E.Tag.hidden = false; E.Tag.className = `tag ${cls}`; E.Tag.textContent = txt; };
  if (cat === 'portrait' && p && p.dist && S.facing === 'environment') {
    const d = p.dist;
    E.M.hidden = false;
    E.Mk.style.left = `${clamp((d - 0.8) / 4.2, 0, 1) * 100}%`;
    // movement over the last ~1 s: distance or position still changing = "adjusting"
    const h = (S.distHist = (S.distHist || []).filter((q) => t - q.t < 1100));
    h.push({ t, d, cx: p.cx });
    const moving = h.length > 2 && (Math.abs(h[0].d - d) > 0.18 || Math.abs(h[0].cx - p.cx) > 0.05);
    const good = (p.feet || d >= 1.6) && d <= 5;
    if (good && !moving) {
      S.holdSince = S.holdSince || t;
      E.T.textContent = 'Distance good, hold still';
      E.Sub.textContent = `About ${d.toFixed(1)} m. Starting the analysis in a moment…`;
      tag('ok', '✓ Good distance'); E.Skip.hidden = true;
      if (!S.autoStarted && t - S.holdSince > 1500) { S.autoStarted = true; startScan(); }
      return;
    }
    S.holdSince = 0;
    if (moving) {
      E.T.textContent = good ? 'Nearly there' : d < 1.6 ? 'Step back a little more' : 'Come a little closer';
      E.Sub.textContent = `About ${d.toFixed(1)} m. Keep going, I’m watching the distance.`;
      tag('info', '↔ Adjusting'); E.Skip.hidden = good;
      return;
    }
    if (!p.feet && d < 1.6) {
      E.T.textContent = 'Step back a little';
      E.Sub.textContent = `About ${(2.0 - d).toFixed(1)} m. Leaving room around them gives me more ways to frame.`;
      tag('warn', '↙ Step back'); E.Skip.hidden = false;
    } else if (d > 5) {
      E.T.textContent = 'Move a little closer';
      E.Sub.textContent = `About ${(d - 3.5).toFixed(1)} m, so they stand out from the background.`;
      tag('warn', 'Closer'); E.Skip.hidden = false;
    } else {
      E.T.textContent = 'Distance looks good';
      E.Sub.textContent = `About ${d.toFixed(1)} m. Step back for more scene, closer for more of them.`;
      tag('ok', '✓ Good distance'); E.Skip.hidden = true;
    }
  } else {
    E.M.hidden = true; E.Skip.hidden = true;
    if (!vision.ready) { E.T.textContent = 'Ready when you are'; E.Sub.textContent = 'Frame your scene roughly and tap Start composing.'; E.Tag.hidden = true; return; }
    const sub = vision.mainSubject();
    E.T.textContent = cat === 'portrait' ? 'Subject found' : `${catName(cat).replace(/^\w/, (m) => m.toUpperCase())} scene`;
    E.Sub.textContent = sub && sub.kind !== 'person' ? `I can see the ${sub.label}. Hold steady and I’ll plan the best framings.` : 'Hold steady and I’ll plan the best framings.';
    tag('info', catName(cat));
  }
}

async function startScan() {
  if (S.mode !== 'distance' && S.mode !== 'options') return;
  S.mode = 'scan';
  $('card').hidden = true;
  toast('Analysing the composition. Hold the phone steady…');
  // snapshot of the current frame
  const snap = document.createElement('canvas');
  snap.width = 768; snap.height = 1024;
  vision.grab(video, S.geom, snap.getContext('2d'), 768);
  const sub = vision.mainSubject();
  S.snap = {
    canvas: snap,
    subject: sub ? { kind: sub.kind, label: sub.label, box: { ...sub.box } } : null,
    R0: S.R && S.facing === 'environment' ? S.R.map((r) => r.slice()) : null,
    summary: vision.summary(),
    edges: vision.edges.length ? vision.edges.slice() : Array.from({ length: 120 }, () => [Math.random(), Math.random()]),
  };
  const minWait = sleep(1500);
  let plan, note = '';
  const can = canSpend();
  if (can.ok) {
    S.abort = new AbortController();
    const timer = setTimeout(() => S.abort && S.abort.abort(), 40000);
    try {
      const b64 = snap.toDataURL('image/jpeg', 0.85).split(',')[1];
      plan = await planWithClaude(b64, S.snap.summary, S.abort.signal);
    } catch (e) {
      if (S.mode !== 'scan') return;
      console.warn(e);
      plan = planOnDevice(vision);
      note = e.name === 'AbortError' ? 'Claude took too long, so these are on-device suggestions.'
        : e.status === 401 ? 'Your Claude key was rejected. Check it in Settings. Showing on-device suggestions.'
          : `Couldn’t reach Claude (${e.message}). Showing on-device suggestions.`;
    } finally { clearTimeout(timer); S.abort = null; }
  } else {
    plan = planOnDevice(vision);
    note = can.reason === 'nokey' ? 'Add your Claude API key in Settings for Alpha’s full analysis. These are on-device suggestions.'
      : can.reason === 'cap' ? `You’ve reached this month’s US$${settings.cap} cap, so these are on-device suggestions.`
        : 'You’re offline, so these are on-device suggestions.';
  }
  await minWait;
  if (S.mode !== 'scan') return;
  S.plan = plan;
  hideToast();
  showOptions(note);
}

const RULE = { thirds_left: 'Left third', thirds_right: 'Right third', center: 'Centred', golden: 'Golden ratio', symmetry: 'Symmetry', leading_lines: 'Leading lines', low_horizon: 'Low horizon', high_horizon: 'High horizon', frame_within_frame: 'Frame in frame' };
function showOptions(note) {
  S.mode = 'options';
  const P = S.plan, f = byId(P.filter.id);
  $('sheetTitle').textContent = `Alpha’s ${P.options.length} ways to shoot`;
  $('sheetSub').textContent = P.scene.subject ? `For ${P.scene.subject}. Try each one and shoot a few.` : 'Try each one and shoot a few to find your favourite.';
  const box = $('opts');
  box.innerHTML = '';
  P.options.forEach((o, i) => {
    const b = document.createElement('button');
    b.className = `opt${i === P.best ? ' best' : ''}`;
    const img = document.createElement('img');
    img.src = renderThumb(S.snap.canvas, o.crop, f.params, P.filter.strength);
    const t = document.createElement('b'); t.textContent = `${NUM[i]} ${o.title}`;
    const s = document.createElement('small'); s.textContent = `${(1 / o.crop.k).toFixed(1)}× · ${RULE[o.rule] || o.rule}${i === P.best ? ' · Alpha’s pick' : ''}`;
    b.append(img, t, s);
    b.addEventListener('click', () => startGuide(i));
    box.append(b);
  });
  const notes = [];
  if (P.distance && P.distance.action !== 'ok' && P.distance.meters > 0.2) notes.push(`Tip: ${P.distance.action === 'step_back' ? 'step back' : 'move closer'} about ${(+P.distance.meters).toFixed(1)} m. ${P.distance.tip || ''}`);
  notes.push(`Filter: ${f.name}. ${P.filter.why}`);
  if (note) notes.push(note);
  $('sheetNote').hidden = false;
  $('sheetNote').textContent = notes.join('  ·  ');
  $('sheet').hidden = false;
}

$('sheetClose').addEventListener('click', () => { if (S.plan) startGuide(S.plan.best); });
$('switchPlan').addEventListener('click', () => { if (S.plan) { unlock(); S.mode = 'options'; $('switchPlan').hidden = true; showOptions(''); } });

function renderThumb(src, crop, params, amt) {
  thumbR.draw(src, src.width, src.height, { rot: 0, mirror: false, frame: { x: 0, y: 0, w: 1, h: 1 }, crop: cropRect(crop) }, params, amt, 3);
  return thumbCanvas.toDataURL('image/jpeg', 0.8);
}

function startGuide(i) {
  S.opt = S.plan.options[i];
  S.mode = 'guide';
  $('sheet').hidden = true;
  $('switchPlan').hidden = false;
  S.locked = false;
  S.guide = { start: performance.now(), phase: 'show', crop: { ...S.opt.crop }, target: { ...S.opt.crop }, rem: { x: 0, y: 0 }, prevFilter: null };
  S.viewT = { cx: 0.5, cy: 0.5, k: 1 };
  const how = S.snap.subject ? 'Keep the phone where it is and turn your wrist until the crosshair sits inside the ring.'
    : S.snap.R0 ? 'Slowly turn the phone until the crosshair sits inside the ring.' : 'Frame it like the box shows, then shoot.';
  toast(`${S.opt.tip ? S.opt.tip + ' ' : ''}${how}`);
}

function tickGuide(t) {
  const g = S.guide, c = g.crop;
  let T = null;
  const sub = vision.mainSubject();
  const s0 = S.snap.subject;
  if (s0 && sub && sub.kind === s0.kind) {
    const b0 = s0.box, b = sub.box;
    const size0 = s0.kind === 'person' ? b0.h : Math.max(b0.w, b0.h);
    const size = sub.kind === 'person' ? b.h : Math.max(b.w, b.h);
    const k = clamp(c.k * clamp(size / Math.max(size0, 0.01), 0.8, 1.25), 1 / 3, 1);
    const rx = (b0.x + b0.w / 2 - c.cx) / c.k, ry = (b0.y + b0.h / 2 - c.cy) / c.k;
    T = { cx: b.x + b.w / 2 - rx * k, cy: b.y + b.h / 2 - ry * k, k };
  } else if (S.snap.R0 && S.R) {
    const f = 0.5 / Math.tan((HFOV_1X * Math.PI) / 360);
    const tx = (c.cx - 0.5) / f, ty = (c.cy - 0.5) * (4 / 3) / f;
    const { px, py } = relDir(S.snap.R0, S.R);
    T = { cx: 0.5 + (tx - px) * f, cy: 0.5 + (ty - py) * f * 0.75, k: c.k };
  } else {
    T = { ...c };
  }
  const a = 0.35;
  g.target = { cx: g.target.cx + (T.cx - g.target.cx) * a, cy: g.target.cy + (T.cy - g.target.cy) * a, k: g.target.k + (T.k - g.target.k) * a };
  T = g.target;
  if (g.phase === 'show') {
    S.viewT = { cx: 0.5, cy: 0.5, k: 1 };
    if (t - g.start > 1100) { g.phase = 'aim'; g.aimStart = t; markZoom(); }
    return;
  }
  if (!S.locked && !g.hint2 && t - g.aimStart > 5000) {
    g.hint2 = true;
    toast('Now move the phone slowly so the two rings meet.');
  }
  const k = T.k;
  const maxA = 0.3 * (1 - k);
  let wc = { x: 0.5 + clamp(T.cx - 0.5, -maxA, maxA), y: 0.5 + clamp(T.cy - 0.5, -maxA, maxA) };
  g.rem = { x: (T.cx - wc.x) / k, y: (T.cy - wc.y) / k };
  const d = Math.hypot(g.rem.x, g.rem.y);
  if (!S.locked && d < 0.06) lock();
  else if (S.locked && d > 0.14) unlock();
  if (S.locked) wc = { x: clamp(T.cx, k / 2, 1 - k / 2), y: clamp(T.cy, k / 2, 1 - k / 2) };
  S.viewT = { cx: wc.x, cy: wc.y, k };
  if (t - (g.lastZ || 0) > 400) { g.lastZ = t; markZoom(); }
}

function tiltHint() {
  if (!S.opt || !S.R) return '';
  const p = S.pitch, o = S.opt;
  if (o.camera_height === 'overhead' || o.shot === 'overhead') return p > -65 ? 'Point straight down over it' : '';
  if (o.tilt === 'up' && p < 4) return 'Tilt the phone up a little';
  if (o.tilt === 'down' && p > -4) return 'Tilt the phone down a little';
  if (o.tilt === 'level' && Math.abs(p) > 9) return p > 0 ? 'Level the phone (tilt down)' : 'Level the phone (tilt up)';
  return '';
}

function lock() {
  S.locked = true;
  vf.classList.add('locked');
  $('shutter').classList.add('ready');
  try { navigator.vibrate && navigator.vibrate(15); } catch { /* no haptics */ }
  if (!S.guide.prevFilter) {
    S.guide.prevFilter = { id: S.filterId, amt: S.amount };
    const f = byId(S.plan.filter.id);
    S.filterId = f.id; S.amount = S.plan.filter.strength;
    updateFilterUI();
    toast(`Applied ${f.name}. ${S.plan.filter.why}`, () => {
      S.filterId = S.guide.prevFilter.id; S.amount = S.guide.prevFilter.amt; updateFilterUI(); hideToast();
    });
    const why = S.opt.why;
    clearTimeout(S.whyT);
    S.whyT = setTimeout(() => { if (S.locked && S.mode === 'guide') toast(`${S.opt.title}: ${why}`); }, 4200);
  } else {
    toast('Locked in. Tap the shutter.');
  }
}

function unlock(silent) {
  if (!S.locked) { vf.classList.remove('locked'); $('shutter').classList.remove('ready'); return; }
  S.locked = false;
  vf.classList.remove('locked');
  $('shutter').classList.remove('ready');
  if (!silent && S.mode === 'guide') toast('Lost the framing. Find the ring again.');
}

// ---------------- orientation maths ----------------
function rotMatrix(al, be, ga) {
  const a = al * RAD, b = be * RAD, g = ga * RAD;
  const cA = Math.cos(a), sA = Math.sin(a), cB = Math.cos(b), sB = Math.sin(b), cG = Math.cos(g), sG = Math.sin(g);
  return [
    [cA * cG - sA * sB * sG, -cB * sA, cG * sA * sB + cA * sG],
    [cG * sA + cA * sB * sG, cA * cB, sA * sG - cA * cG * sB],
    [-cB * sG, sB, cB * cG],
  ];
}
function relDir(R0, R) {
  const f = [-R[0][2], -R[1][2], -R[2][2]];
  const f0 = [0, 1, 2].map((j) => R0[0][j] * f[0] + R0[1][j] * f[1] + R0[2][j] * f[2]);
  const z = Math.max(1e-3, -f0[2]);
  return { px: f0[0] / z, py: -f0[1] / z };
}

// ---------------- toast / status / loading ----------------
function toast(text, undo) {
  $('toastText').textContent = text;
  $('toast').hidden = false;
  const u = $('toastUndo');
  u.hidden = !undo; u.onclick = undo || null;
  clearTimeout(S.toastT);
  S.toastT = setTimeout(hideToast, Math.max(4500, text.length * 70));
}
function hideToast() { $('toast').hidden = true; }
function setStatus(t) { $('status').textContent = t; }
function showLoading(t) { $('loading').hidden = false; $('loadingText').textContent = t; }
function hideLoading() { $('loading').hidden = true; }

// ---------------- filters UI ----------------
$('filterBtn').addEventListener('click', () => {
  const st = $('strip');
  st.hidden = !st.hidden;
  if (!st.hidden) buildChips();
});

function buildFamilies() {
  $('fam').innerHTML = FAMILIES.map((f) => `<button data-f="${f.id}" class="${f.id === S.fam ? 'on' : ''}">${f.name}</button>`).join('');
  $('fam').querySelectorAll('button').forEach((b) => b.addEventListener('click', () => { S.fam = b.dataset.f; buildFamilies(); buildChips(); }));
}

function chipThumbs() {
  // render each filter on a small square of the current frame
  const src = vision.cv;
  const out = {};
  if (!video.videoWidth || !thumbR) return out;
  for (const f of FILTERS) {
    thumbR.draw(src, src.width, src.height, { rot: 0, mirror: false, frame: { x: 0, y: 0, w: 1, h: 1 }, crop: { x: 0.1, y: 0.2, w: 0.8, h: 0.6 } }, f.params, 1, 2);
    out[f.id] = thumbCanvas.toDataURL('image/jpeg', 0.6);
  }
  return out;
}

function buildChips(container = $('chips'), sel = () => S.filterId, onPick = (id) => { S.filterId = id; S.amount = id === 'original' ? 1 : S.amount; updateFilterUI(); }) {
  const thumbs = chipThumbs();
  const list = FILTERS.filter((f) => container !== $('chips') || S.fam === 'all' || f.family === S.fam || f.id === 'original');
  container.innerHTML = '';
  for (const f of list) {
    const b = document.createElement('button');
    b.className = `fchip${f.id === sel() ? ' on' : ''}`;
    b.dataset.id = f.id;
    const i = document.createElement('i');
    i.style.backgroundImage = thumbs[f.id] ? `url(${thumbs[f.id]})` : `linear-gradient(135deg, ${f.swatch[0]}, ${f.swatch[1]})`;
    b.append(i, document.createTextNode(f.name));
    if (container === $('chips') && f.id === S.pick) { const e = document.createElement('em'); e.textContent = 'α pick'; b.append(e); }
    b.addEventListener('click', () => { onPick(f.id); container.querySelectorAll('.fchip').forEach((x) => x.classList.toggle('on', x.dataset.id === f.id)); });
    container.append(b);
  }
}

function markPick() {
  $('chips').querySelectorAll('.fchip').forEach((b) => {
    const has = b.querySelector('em');
    if (b.dataset.id === S.pick && !has) { const e = document.createElement('em'); e.textContent = 'α pick'; b.append(e); }
    if (b.dataset.id !== S.pick && has) has.remove();
  });
}

function updateFilterUI() {
  S.forceDraw = true;
  const f = byId(S.filterId);
  $('filterName').textContent = f.name;
  $('filterSw').style.background = `linear-gradient(135deg, ${f.swatch[0]}, ${f.swatch[1]})`;
  $('amt').value = Math.round(S.amount * 100); $('amtOut').textContent = Math.round(S.amount * 100);
  $('chips').querySelectorAll('.fchip').forEach((x) => x.classList.toggle('on', x.dataset.id === S.filterId));
}
$('amt').addEventListener('input', (e) => { S.forceDraw = true; S.amount = e.target.value / 100; $('amtOut').textContent = e.target.value; });

$('gridBtn').addEventListener('click', async () => {
  settings.grid = !settings.grid;
  $('gridBtn').classList.toggle('on', settings.grid);
  if (settings.grid && !S.R) await requestMotion();
});
$('gridBtn').classList.toggle('on', settings.grid);

// ---------------- capture ----------------
let audioCtx = null;
function unlockAudio() {
  try { if (!audioCtx) audioCtx = new (window.AudioContext || window.webkitAudioContext)(); if (audioCtx.state === 'suspended') audioCtx.resume(); } catch { /* no audio */ }
}
function click() {
  if (!audioCtx) return;
  try {
    const n = audioCtx.sampleRate * 0.06, buf = audioCtx.createBuffer(1, n, audioCtx.sampleRate), d = buf.getChannelData(0);
    for (let i = 0; i < n; i++) d[i] = (Math.random() * 2 - 1) * Math.pow(1 - i / n, 3) * 0.5;
    const s = audioCtx.createBufferSource(); s.buffer = buf; s.connect(audioCtx.destination); s.start();
  } catch { /* ignore */ }
}

// Shutter: iPhone's own camera (best quality) or an instant grab of the live frame.
$('shutter').addEventListener('click', () => {
  unlockAudio();
  if (settings.shutter === 'iphone') nativeShot(); else capture();
});

const nativeInput = $('nativeInput'), photoInput = $('photoInput');

function nativeShot() {
  if (!S.geom) return;
  const g = S.guide;
  S.pending = {
    view: cropRect(S.view), filterId: S.filterId, amount: S.amount,
    coach: S.mode === 'guide' && S.plan && g && S.snap
      ? { crop: { ...g.crop }, subject0: S.snap.subject, plan: S.plan, opt: S.opt, locked: S.locked } : null,
  };
  nativeInput.setAttribute('capture', S.facing === 'user' ? 'user' : 'environment');
  nativeInput.value = '';
  nativeInput.click();
}

nativeInput.addEventListener('change', async () => {
  const f = nativeInput.files && nativeInput.files[0];
  if (f && S.pending) await processShot(f, S.pending);
  S.pending = null;
});
nativeInput.addEventListener('cancel', () => setTimeout(reviveCamera, 200));
window.addEventListener('focus', () => setTimeout(reviveCamera, 400));

// The system camera borrows the hardware; restart our stream if it was interrupted.
function reviveCamera() {
  if (!S.started || $('cam').hidden || document.hidden) return;
  const tr = S.stream && S.stream.getVideoTracks()[0];
  if (!tr || tr.readyState !== 'live' || tr.muted || video.paused) startCamera().catch(() => {});
}

function loadImage(file) {
  return new Promise((res, rej) => {
    const img = new Image();
    img.onload = () => { img._static = true; res(img); };
    img.onerror = () => rej(new Error('Could not read that photo.'));
    img.src = URL.createObjectURL(file);
  });
}

// Draw a region (normalised frame) of an image into a canvas whose long side is maxSide.
function regionCanvas(img, frame, maxSide) {
  const iw = img.naturalWidth || img.width, ih = img.naturalHeight || img.height;
  const sw = frame.w * iw, sh = frame.h * ih;
  const s = Math.min(1, maxSide / Math.max(sw, sh));
  const c = document.createElement('canvas');
  c.width = Math.max(1, Math.round(sw * s)); c.height = Math.max(1, Math.round(sh * s));
  c.getContext('2d').drawImage(img, frame.x * iw, frame.y * ih, sw, sh, 0, 0, c.width, c.height);
  return c;
}

// Re-place a planned crop relative to where the subject is in a new photo.
function mapCrop(c, s0, v) {
  const sub = v && v.mainSubject();
  if (!s0 || !sub || sub.kind !== s0.kind) return null;
  const b0 = s0.box, b = sub.box;
  const size0 = s0.kind === 'person' ? b0.h : Math.max(b0.w, b0.h);
  const size = sub.kind === 'person' ? b.h : Math.max(b.w, b.h);
  const k = clamp(c.k * clamp(size / Math.max(size0, 0.01), 0.7, 1.4), 1 / 3, 1);
  const rx = (b0.x + b0.w / 2 - c.cx) / c.k, ry = (b0.y + b0.h / 2 - c.cy) / c.k;
  return cropRect({ cx: b.x + b.w / 2 - rx * k, cy: b.y + b.h / 2 - ry * k, k });
}

async function processShot(file, pending) {
  showLoading('Developing your photo…');
  try {
    const img = await loadImage(file);
    const iw = img.naturalWidth, ih = img.naturalHeight;
    const portrait = ih >= iw;
    const frame = portrait ? frameGeom(iw, ih, 0).frame : { x: 0, y: 0, w: 1, h: 1 };
    let crop = portrait ? { ...pending.view } : { x: 0, y: 0, w: 1, h: 1 };
    let snap = null, filterId = pending.filterId, amount = pending.amount, why = '';
    const co = pending.coach;
    if (co) {
      if (portrait) {
        snap = await vision.analyse(regionCanvas(img, frame, 960));
        crop = mapCrop(co.crop, co.subject0, snap) || cropRect(co.crop);
      }
      filterId = co.plan.filter.id; amount = co.plan.filter.strength;
      why = `${byId(filterId).name}: ${co.plan.filter.why}`;
    }
    S.res = {
      src: img, srcW: iw, srcH: ih, frame, crop, filterId, amount, why, blob: null,
      original: file, source: 'iphone', plan: co ? co.plan : null, snap, subject0: co ? co.subject0 : null,
      optIndex: co ? co.plan.options.indexOf(co.opt) : -1,
      meta: { filter: filterId, plan: co && co.opt ? co.opt.title : null, source: 'iphone' },
    };
    hideLoading();
    openResult();
  } catch (e) {
    hideLoading();
    toast(e.message || 'Could not process the photo.');
  }
}

// Instant mode: grab the live frame.
function capture() {
  if (!video.videoWidth || !S.geom) return;
  click();
  const fl = $('flash'); fl.classList.remove('go'); void fl.offsetWidth; fl.classList.add('go');
  const g = S.geom, crop = cropRect(S.view);
  const fw = g.frame.w * g.rw, fh = g.frame.h * g.rh;
  let W = Math.round(crop.w * fw), H = Math.round(crop.h * fh);
  const sc = Math.min(1, 4096 / Math.max(W, H));
  W = Math.round(W * sc); H = Math.round(H * sc);
  capCanvas.width = W; capCanvas.height = H;
  cap.draw(video, video.videoWidth, video.videoHeight, { rot: g.rot, mirror: g.mirror, frame: g.frame, crop }, byId('original').params, 0, 0);
  const raw = document.createElement('canvas');
  raw.width = W; raw.height = H;
  raw.getContext('2d').drawImage(capCanvas, 0, 0);
  raw._static = true;
  const coach = S.mode === 'guide' && S.locked && S.plan;
  S.res = {
    src: raw, srcW: W, srcH: H, frame: { x: 0, y: 0, w: 1, h: 1 }, crop: { x: 0, y: 0, w: 1, h: 1 },
    filterId: S.filterId, amount: S.amount, blob: null, original: null, source: 'live', plan: null,
    why: coach ? `${byId(S.plan.filter.id).name}: ${S.plan.filter.why}` : '',
    meta: { filter: S.filterId, plan: S.opt ? S.opt.title : null, source: 'live' },
  };
  openResult();
}

// Edit from Photos
$('photosBtn').addEventListener('click', () => { photoInput.value = ''; photoInput.click(); });
photoInput.addEventListener('change', async () => {
  const f = photoInput.files && photoInput.files[0];
  if (!f) return;
  showLoading('Opening photo…');
  try {
    const img = await loadImage(f);
    S.res = {
      src: img, srcW: img.naturalWidth, srcH: img.naturalHeight, frame: { x: 0, y: 0, w: 1, h: 1 }, crop: { x: 0, y: 0, w: 1, h: 1 },
      filterId: 'original', amount: 1, why: '', blob: null, original: null, source: 'library', plan: null, optIndex: -1,
      meta: { source: 'library' },
    };
    hideLoading();
    openResult();
    askAlpha();
  } catch (e) { hideLoading(); toast(e.message); }
});

// ---------------- result ----------------
function resPreview() {
  const r = S.res;
  if (!r.preview) { r.preview = regionCanvas(r.src, r.frame, 1600); r.preview._static = true; }
  return r.preview;
}
function resGeom(crop) { return { rot: 0, mirror: false, frame: { x: 0, y: 0, w: 1, h: 1 }, crop: crop || S.res.crop }; }

function openResult() {
  $('cam').hidden = true;
  $('result').hidden = false;
  const r = S.res;
  $('resTitle').textContent = r.source === 'library' ? 'Edit with Alpha' : 'Alpha’s edit';
  $('resRetake').textContent = r.source === 'library' ? 'Close' : 'Retake';
  $('resSave').textContent = 'Save to Photos';
  $('resAsk').hidden = !!r.plan && r.source !== 'library';
  $('resAsk').disabled = false; $('resAskTxt').textContent = r.plan ? 'Ask Alpha again' : 'Ask Alpha';
  refreshResult();
}

function refreshResult() {
  const r = S.res;
  $('resWhy').hidden = !r.why; $('resWhy').textContent = r.why;
  layoutResult();
  buildChips($('resChips'), () => r.filterId, (id) => { r.filterId = id; r.blob = null; drawRes(); });
  const chips = $('resChips').querySelectorAll('.fchip i');
  const pv = resPreview(), c = r.crop;
  const inner = { x: c.x + 0.1 * c.w, y: c.y + 0.2 * c.h, w: 0.8 * c.w, h: 0.6 * c.h };
  FILTERS.forEach((f, idx) => {
    if (!chips[idx]) return;
    thumbR.draw(pv, pv.width, pv.height, resGeom(inner), f.params, 1, 2);
    chips[idx].style.backgroundImage = `url(${thumbCanvas.toDataURL('image/jpeg', 0.6)})`;
  });
  $('resAmt').value = Math.round(r.amount * 100); $('resAmtOut').textContent = $('resAmt').value;
  buildFrames();
  drawRes();
}

// Framing chips: Alpha's options re-placed on this photo, plus the full frame.
function optionCrop(o) {
  const r = S.res;
  if (r.source === 'iphone' && r.snap) return mapCrop(o.crop, r.subject0, r.snap) || cropRect(o.crop);
  return cropRect(o.crop);
}
function buildFrames() {
  const r = S.res, box = $('resFrames');
  box.innerHTML = '';
  if (!r.plan) return;
  const items = r.plan.options.map((o, i) => ({ label: `${NUM[i]} ${o.title}`, crop: optionCrop(o), i }));
  items.push({ label: 'Full photo', crop: { x: 0, y: 0, w: 1, h: 1 }, i: -2 });
  for (const it of items) {
    const b = document.createElement('button');
    b.textContent = it.label;
    const same = Math.abs(it.crop.x - r.crop.x) + Math.abs(it.crop.y - r.crop.y) + Math.abs(it.crop.w - r.crop.w) < 0.01;
    b.className = same ? 'on' : '';
    b.addEventListener('click', () => { r.crop = it.crop; r.blob = null; refreshResult(); });
    box.append(b);
  }
}

function layoutResult() {
  if (!S.res) return;
  const r = S.res;
  const wrap = document.querySelector('.res-wrap').getBoundingClientRect();
  const ar = (r.crop.w * r.frame.w * r.srcW) / (r.crop.h * r.frame.h * r.srcH);
  let w = wrap.width - 12, h = w / ar;
  if (h > wrap.height) { h = wrap.height; w = h * ar; }
  const c = $('resView'), dpr = Math.min(window.devicePixelRatio || 1, 2);
  c.style.width = `${w}px`; c.style.height = `${h}px`;
  c.width = Math.max(1, Math.round(w * dpr)); c.height = Math.max(1, Math.round(h * dpr));
  drawRes();
}

function drawRes(amountOverride) {
  if (!S.res) return;
  const pv = resPreview();
  try {
    resR.draw(pv, pv.width, pv.height, resGeom(), byId(S.res.filterId).params, amountOverride ?? S.res.amount, 7);
  } catch (e) { console.warn(e); }
}

async function askAlpha() {
  const r = S.res;
  if (!r) return;
  const btn = $('resAsk');
  btn.hidden = false; btn.disabled = true; $('resAskTxt').textContent = 'Alpha is looking…';
  try {
    const v = await vision.analyse(regionCanvas(r.src, r.frame, 960));
    let plan, note = '';
    const can = canSpend();
    if (can.ok) {
      try {
        const big = regionCanvas(r.src, r.frame, 1024);
        plan = await planWithClaude(big.toDataURL('image/jpeg', 0.85).split(',')[1], v.summary(), undefined, 'photo');
      } catch (e) {
        plan = planOnDevice(v);
        note = e.status === 401 ? 'Your Claude key was rejected, so this is an on-device edit.' : 'Couldn’t reach Claude, so this is an on-device edit.';
      }
    } else {
      plan = planOnDevice(v);
      note = can.reason === 'nokey' ? 'Add your Claude key in Settings for Alpha’s full edit.' : can.reason === 'cap' ? `Monthly cap of US$${settings.cap} reached, so this is an on-device edit.` : 'Offline, so this is an on-device edit.';
    }
    if (S.res !== r) return;
    plan.options.forEach((o) => { o.crop = { cx: o.crop.cx, cy: o.crop.cy, k: o.crop.k }; });
    r.plan = plan; r.snap = null;
    r.crop = cropRect(plan.options[plan.best].crop);
    r.filterId = plan.filter.id; r.amount = plan.filter.strength;
    r.why = `${byId(r.filterId).name}: ${plan.filter.why}${note ? ` (${note})` : ''}`;
    r.blob = null;
    $('resAskTxt').textContent = 'Ask Alpha again';
    refreshResult();
  } catch (e) {
    console.warn(e);
    $('resAskTxt').textContent = 'Ask Alpha';
  } finally { btn.disabled = false; }
}
$('resAsk').addEventListener('click', askAlpha);

$('resAmt').addEventListener('input', (e) => { S.res.amount = e.target.value / 100; S.res.blob = null; $('resAmtOut').textContent = e.target.value; drawRes(); });
const cmp = $('resCompare');
cmp.addEventListener('pointerdown', () => drawRes(0));
['pointerup', 'pointerleave', 'pointercancel'].forEach((ev) => cmp.addEventListener(ev, () => drawRes()));

$('resBack').addEventListener('click', backToCam);
$('resRetake').addEventListener('click', backToCam);
function backToCam() {
  $('result').hidden = true; $('cam').hidden = false; S.res = null;
  resR.release(); thumbR.release(); cap.release();
  sizeCanvases();
  setTimeout(reviveCamera, 100);
}

// Full-quality export from the original pixels.
async function exportResult() {
  const r = S.res;
  let W = r.crop.w * r.frame.w * r.srcW, H = r.crop.h * r.frame.h * r.srcH;
  const sc = Math.min(1, 4096 / Math.max(W, H));
  W = Math.round(W * sc); H = Math.round(H * sc);
  capCanvas.width = W; capCanvas.height = H;
  let src = r.src, frame = r.frame;
  try {
    cap.draw(src, r.srcW, r.srcH, { rot: 0, mirror: false, frame, crop: r.crop }, byId(r.filterId).params, r.amount, 7);
  } catch (e) {
    // very large photo: fall back to a 4096 px copy
    src = regionCanvas(r.src, r.frame, 4096); src._static = true; frame = { x: 0, y: 0, w: 1, h: 1 };
    cap.draw(src, src.width, src.height, { rot: 0, mirror: false, frame, crop: r.crop }, byId(r.filterId).params, r.amount, 7);
  }
  const gw = cap.gl.drawingBufferWidth, gh = cap.gl.drawingBufferHeight;
  const out = document.createElement('canvas');
  out.width = gw; out.height = gh;
  const x = out.getContext('2d');
  x.drawImage(capCanvas, 0, 0, gw, gh, 0, 0, gw, gh);
  cap.release();
  if (settings.watermark) {
    const s = Math.max(14, gw * 0.026);
    x.font = `600 ${s}px -apple-system, "Helvetica Neue", sans-serif`;
    x.textAlign = 'center'; x.textBaseline = 'alphabetic';
    x.shadowColor = 'rgba(0,0,0,.35)'; x.shadowBlur = s * 0.4;
    x.fillStyle = 'rgba(255,255,255,.85)';
    x.fillText('SHOT ON  α  ALPHA', gw / 2, gh - s * 1.6);
  }
  const blob = await new Promise((res) => out.toBlob(res, 'image/jpeg', 0.93));
  const th = document.createElement('canvas');
  th.width = 240; th.height = Math.round(240 * gh / gw);
  th.getContext('2d').drawImage(out, 0, 0, th.width, th.height);
  const thumb = await new Promise((res) => th.toBlob(res, 'image/jpeg', 0.8));
  out.width = 1; out.height = 1;
  return { blob, thumb, w: gw, h: gh };
}

$('resSave').addEventListener('click', async () => {
  const btn = $('resSave');
  try {
    if (!S.res.blob) {
      btn.textContent = 'Preparing…';
      const { blob, thumb } = await exportResult();
      S.res.blob = blob;
      await addShot(blob, thumb, S.res.meta);
      loadLastThumb();
    }
    const extra = settings.keepOriginal && S.res.original ? [S.res.original] : [];
    await shareBlob(S.res.blob, extra);
    btn.textContent = 'Saved ✓';
  } catch (e) {
    if (e && e.name === 'NotAllowedError') btn.textContent = 'Ready: tap again to save';
    else if (e && e.name === 'AbortError') btn.textContent = 'Save to Photos';
    else { btn.textContent = 'Save to Photos'; console.warn(e); }
  }
});

async function shareBlob(blob, extra = []) {
  const d = new Date(), p = (n) => String(n).padStart(2, '0');
  const stamp = `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}_${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
  const files = [new File([blob], `Alpha_${stamp}.jpg`, { type: 'image/jpeg' })];
  extra.forEach((f, i) => files.push(new File([f], `Alpha_${stamp}_original${i ? i : ''}.${(f.type || 'image/jpeg').includes('png') ? 'png' : 'jpg'}`, { type: f.type || 'image/jpeg' })));
  if (navigator.canShare && navigator.canShare({ files })) {
    await navigator.share({ files });
  } else if (navigator.canShare && navigator.canShare({ files: [files[0]] })) {
    await navigator.share({ files: [files[0]] });
  } else {
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob); a.download = files[0].name;
    document.body.append(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 4000);
  }
}

// ---------------- gallery ----------------
async function loadLastThumb() {
  const all = await listShots();
  const img = $('lastThumb');
  if (all[0]) img.src = URL.createObjectURL(all[0].thumb || all[0].blob); else img.removeAttribute('src');
}
$('galleryBtn').addEventListener('click', openGallery);
$('galBack').addEventListener('click', () => {
  if (!$('galView').hidden) { $('galView').hidden = true; return; }
  $('gallery').hidden = true; $('cam').hidden = false; sizeCanvases();
});
async function openGallery() {
  $('cam').hidden = true; $('gallery').hidden = false; $('galView').hidden = true;
  const all = await listShots();
  const g = $('galGrid');
  g.innerHTML = '';
  $('galEmpty').hidden = all.length > 0;
  for (const s of all) {
    const img = document.createElement('img');
    img.src = URL.createObjectURL(s.thumb || s.blob);
    img.addEventListener('click', () => {
      $('galImg').src = URL.createObjectURL(s.blob);
      $('galView').hidden = false;
      $('galShare').onclick = () => shareBlob(s.blob).catch(() => {});
      $('galDel').onclick = async () => { await delShot(s.id); loadLastThumb(); openGallery(); };
    });
    g.append(img);
  }
}

// ---------------- settings ----------------
$('settingsBtn').addEventListener('click', openSettings);
$('setClose').addEventListener('click', () => { $('settings').hidden = true; });
function openSettings() {
  $('setKey').value = settings.key;
  $('setModel').value = settings.model;
  $('setCap').value = settings.cap;
  $('setRes').value = settings.res;
  $('setOrient').value = settings.orient;
  $('setWm').checked = settings.watermark;
  $('setShutter').value = settings.shutter;
  $('setKeepOrig').checked = settings.keepOriginal;
  $('setTestOut').textContent = '';
  renderSpend();
  $('settings').hidden = false;
}
function renderSpend() {
  const s = spend();
  $('spendUsd').textContent = `$${s.usd.toFixed(s.usd < 1 ? 3 : 2)}`;
  $('spendCalls').textContent = s.calls;
  $('spendBar').style.width = `${clamp(settings.cap ? s.usd / settings.cap : 1, 0, 1) * 100}%`;
  $('spendBar').style.background = s.usd >= settings.cap ? 'var(--warn)' : 'var(--ok)';
}
$('setKey').addEventListener('change', (e) => { settings.key = e.target.value; });
$('setModel').addEventListener('change', (e) => { settings.model = e.target.value; });
$('setCap').addEventListener('change', (e) => { settings.cap = e.target.value; renderSpend(); });
$('setWm').addEventListener('change', (e) => { settings.watermark = e.target.checked; });
$('setShutter').addEventListener('change', (e) => { settings.shutter = e.target.value; });
$('setKeepOrig').addEventListener('change', (e) => { settings.keepOriginal = e.target.checked; });
$('setOrient').addEventListener('change', (e) => { settings.orient = e.target.value; });
$('setRes').addEventListener('change', async (e) => { settings.res = e.target.value; try { await startCamera(); } catch (er) { toast(cameraError(er)); } });
$('setTest').addEventListener('click', async () => {
  settings.key = $('setKey').value;
  const o = $('setTestOut');
  if (!settings.key) { o.textContent = 'Paste your key first.'; return; }
  o.textContent = 'Testing…';
  try { await testKey(); o.textContent = '✓ Key works'; o.style.color = 'var(--ok)'; }
  catch (e) { o.textContent = `✗ ${e.message}`; o.style.color = 'var(--warn)'; }
  renderSpend();
});

// ---------------- service worker ----------------
if ('serviceWorker' in navigator && location.protocol === 'https:') {
  navigator.serviceWorker.register('sw.js').catch(() => {});
}
