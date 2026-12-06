// Alpha's brain: Claude vision planning (with spend guard) and an on-device fallback.
import { FILTERS, pickFilter, byId } from './filters.js';

export const MODELS = {
  'claude-sonnet-5-5': { name: 'Sonnet 5.5', inUsd: 2, outUsd: 10 },
  'claude-haiku-5-5': { name: 'Haiku 5.5', inUsd: 0.1, outUsd: 0.5 },
};

// ---------- settings & spend ----------
const LS = (k, d) => { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v); } catch { return d; } };
const SS = (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch { /* private mode */ } };

export const settings = {
  get key() { return LS('alpha.key', ''); }, set key(v) { SS('alpha.key', v.trim()); },
  get model() { return LS('alpha.model', 'claude-sonnet-5-5'); }, set model(v) { SS('alpha.model', v); },
  get cap() { return LS('alpha.cap', 5); }, set cap(v) { SS('alpha.cap', Math.max(0, +v || 0)); },
  get watermark() { return LS('alpha.wm', true); }, set watermark(v) { SS('alpha.wm', !!v); },
  get grid() { return LS('alpha.grid', false); }, set grid(v) { SS('alpha.grid', !!v); },
  get res() { return LS('alpha.res2', 'smooth'); }, set res(v) { SS('alpha.res2', v); },
  get shutter() { return LS('alpha.shutter', 'iphone'); }, set shutter(v) { SS('alpha.shutter', v); },
  get keepOriginal() { return LS('alpha.keepOrig', true); }, set keepOriginal(v) { SS('alpha.keepOrig', !!v); },
  get orient() { return LS('alpha.orient', 'auto'); }, set orient(v) { SS('alpha.orient', v); },
};

const monthKey = () => new Date().toISOString().slice(0, 7);
export function spend() {
  const s = LS('alpha.spend', { month: monthKey(), usd: 0, calls: 0, all: 0 });
  if (s.month !== monthKey()) return { month: monthKey(), usd: 0, calls: 0, all: s.all || 0 };
  return s;
}
function addSpend(usd) {
  const s = spend();
  s.usd += usd; s.calls += 1; s.all = (s.all || 0) + usd;
  SS('alpha.spend', s);
  return s;
}
export function canSpend() {
  if (!settings.key) return { ok: false, reason: 'nokey' };
  if (spend().usd >= settings.cap) return { ok: false, reason: 'cap' };
  if (!navigator.onLine) return { ok: false, reason: 'offline' };
  return { ok: true };
}

// ---------- Claude ----------
const SYSTEM = `You are Alpha, an expert photographer standing next to the user, inside their iPhone camera app.
You see one live frame from the main camera (24mm-equivalent, portrait 3:4). Plan how to shoot this scene.
Return 1 to 4 genuinely different compositions (only as many as are truly good; two strong options beat four weak ones) that the user can reach from roughly where they stand by turning the phone, changing camera height and zooming (digital zoom 1x to 3x).
Each composition box is in normalised image coordinates (0 to 1, origin top-left) and outlines exactly what the final photo should contain. The image itself is 3:4, so a box with equal w and h fractions is already a 3:4 photo; the app expands each box to that shape around its centre, so keep w and h roughly equal. Boxes may extend slightly beyond the frame (down to -0.15 or up to 1.15) when the user should turn the phone toward that side.
Composition rules: rule of thirds with lead room in the direction the subject faces or moves; comfortable headroom; never crop at joints (ankles, knees, wrists, elbows); keep full-body shots with feet in frame; for people prefer the classic portrait cuts: full body, 9/10 body (cut at mid-calf, which lengthens the legs), 7/10 body (cut at mid-thigh, outfit plus face) and half body (cut at the waist, intimate); a seated person by a window suits 9/10 at about 1.8x on a third or half body at about 2.4x centred; keep horizons level and on a third; use leading lines, symmetry and frames-within-frames that exist in the scene; avoid poles or signs growing out of heads; give food a hero angle (45 degrees for drinks and tall dishes, overhead for flat plates); for landscapes give the sky or foreground the larger share depending on which is more interesting.
Pick exactly one filter id from the catalogue that best suits subject, light and mood.
All text fields: plain friendly English, short (under 20 words), specific to what you see. The filter "why" names the subject and what the filter does for it, e.g. "Soft glow for the long-haired woman in the beige fluffy coat, keeping detail with a retro digicam feel.", "Soft light and faint colour grain for the short-haired woman thinking by the window, for an old-phone feel.", "Soft glow for the girl in glasses, keeping detail with a retro digital texture."
Filter taste: CCD Glow is the go-to for most daytime portraits, including bright outdoor ones; Phone 2013 suits quiet, moody window light; Portrait 400 suits warm, golden light on skin; Cine 800T suits night and neon.
Composition titles use the cut and the rule, e.g. "7/10 body, right third", "Half body, centred", "9/10 body, left third".`;

const filterIds = FILTERS.filter((f) => f.id !== 'original').map((f) => f.id);

const TOOL = {
  name: 'shot_plan',
  description: 'Return the composition plan for this frame.',
  input_schema: {
    type: 'object',
    properties: {
      scene: {
        type: 'object',
        properties: {
          category: { type: 'string', enum: ['portrait', 'food', 'landscape', 'architecture', 'street', 'pet', 'interior', 'object'] },
          subject: { type: 'string', description: 'short description of the main subject' },
          light: { type: 'string', description: 'short description of the light' },
        },
        required: ['category', 'subject', 'light'],
      },
      distance: {
        type: 'object',
        properties: {
          action: { type: 'string', enum: ['ok', 'step_back', 'step_closer'] },
          meters: { type: 'number' },
          tip: { type: 'string' },
        },
        required: ['action', 'meters', 'tip'],
      },
      options: {
        type: 'array', minItems: 1, maxItems: 4,
        items: {
          type: 'object',
          properties: {
            title: { type: 'string', description: 'e.g. "7/10 body, right third"' },
            shot: { type: 'string', enum: ['full_body', 'nine_tenths', 'seven_tenths', 'half_body', 'close_up', 'wide', 'overhead', 'detail'] },
            rule: { type: 'string', enum: ['thirds_left', 'thirds_right', 'center', 'golden', 'symmetry', 'leading_lines', 'low_horizon', 'high_horizon', 'frame_within_frame'] },
            box: { type: 'object', properties: { x: { type: 'number' }, y: { type: 'number' }, w: { type: 'number' }, h: { type: 'number' } }, required: ['x', 'y', 'w', 'h'] },
            camera_height: { type: 'string', enum: ['eye', 'chest', 'waist', 'low', 'high', 'overhead'] },
            tilt: { type: 'string', enum: ['level', 'up', 'down'] },
            tip: { type: 'string', description: 'how to hold the phone' },
            why: { type: 'string', description: 'why this composition works' },
          },
          required: ['title', 'shot', 'rule', 'box', 'camera_height', 'tilt', 'tip', 'why'],
        },
      },
      best: { type: 'integer', description: 'index of the recommended option' },
      filter: {
        type: 'object',
        properties: {
          id: { type: 'string', enum: filterIds },
          strength: { type: 'number', description: '0.5 to 1' },
          why: { type: 'string' },
        },
        required: ['id', 'strength', 'why'],
      },
    },
    required: ['scene', 'distance', 'options', 'best', 'filter'],
  },
};

const PHOTO_MODE = `
IMPORTANT: this photo has already been taken, so the user can no longer move. Every option is a crop of this photo: keep every box inside 0 to 1 and at least a third of the frame wide; use distance action "ok"; make camera_height "eye", tilt "level" and tip an empty string. Boxes keep the photo's own aspect ratio (equal w and h fractions). Include the full photo as an option only if it is genuinely the best framing.`;

export async function planWithClaude(jpegBase64, context, signal, mode = 'live') {
  const model = settings.model;
  const catalogue = FILTERS.filter((f) => f.id !== 'original').map((f) => `- ${f.id} (${f.name}): ${f.look}`).join('\n');
  const text = `On-device detections for this frame (boxes normalised, may be imperfect):\n${JSON.stringify(context)}\n\nFilter catalogue:\n${catalogue}\n\nCall shot_plan with your plan.`;
  const res = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    signal,
    headers: {
      'content-type': 'application/json',
      'x-api-key': settings.key,
      'anthropic-version': '2023-06-01',
      'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({
      model,
      max_tokens: 4000,
      system: (mode === 'photo' ? SYSTEM + PHOTO_MODE : SYSTEM) + '\nAlways answer by calling the shot_plan tool.',
      tools: [TOOL],
      // Sonnet/Opus 5.5 reject forced tool use ("tool"/"any"), so let Claude choose and prompt it to call the tool.
      tool_choice: { type: 'auto' },
      messages: [{
        role: 'user',
        content: [
          { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: jpegBase64 } },
          { type: 'text', text },
        ],
      }],
    }),
  });
  const data = await res.json().catch(() => ({}));
  if (data.usage) {
    const m = MODELS[model] || MODELS['claude-sonnet-5-5'];
    const inTok = (data.usage.input_tokens || 0) + (data.usage.cache_creation_input_tokens || 0) + (data.usage.cache_read_input_tokens || 0);
    addSpend((inTok * m.inUsd + (data.usage.output_tokens || 0) * m.outUsd) / 1e6);
  }
  if (!res.ok) {
    const msg = data?.error?.message || `HTTP ${res.status}`;
    const err = new Error(msg); err.status = res.status; throw err;
  }
  const block = (data.content || []).find((b) => b.type === 'tool_use');
  if (block) return normalisePlan(block.input, 'claude');
  const textBlock = (data.content || []).find((b) => b.type === 'text');
  const m = textBlock && textBlock.text.match(/\{[\s\S]*\}/);
  if (m) { try { return normalisePlan(JSON.parse(m[0]), 'claude'); } catch (_) { /* fall through */ } }
  throw new Error('No plan returned');
}

export async function testKey() {
  const res = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'content-type': 'application/json', 'x-api-key': settings.key,
      'anthropic-version': '2023-06-01', 'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({ model: settings.model, max_tokens: 5, messages: [{ role: 'user', content: 'Reply OK' }] }),
  });
  const data = await res.json().catch(() => ({}));
  if (data.usage) {
    const m = MODELS[settings.model] || MODELS['claude-sonnet-5-5'];
    addSpend(((data.usage.input_tokens || 0) * m.inUsd + (data.usage.output_tokens || 0) * m.outUsd) / 1e6);
  }
  if (!res.ok) throw new Error(data?.error?.message || `HTTP ${res.status}`);
  return true;
}

// ---------- plan normalisation ----------
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));

// Turn any box into a 3:4 crop window in frame coords (w,h are fractions of frame width/height).
// Because the frame itself is 3:4, a 3:4 crop has equal w and h fractions.
export function toCrop(box) {
  const cx = box.x + box.w / 2, cy = box.y + box.h / 2;
  let k = Math.max(box.w, box.h);
  k = clamp(k, 1 / 3, 1);
  return { cx, cy, k };
}

function normalisePlan(p, source) {
  const opts = (p.options || []).slice(0, 4).map((o) => {
    const b = o.box || { x: 0, y: 0, w: 1, h: 1 };
    const box = { x: +b.x || 0, y: +b.y || 0, w: clamp(+b.w || 1, 0.05, 1.3), h: clamp(+b.h || 1, 0.05, 1.3) };
    return { ...o, box, crop: toCrop(box) };
  });
  if (opts.length === 0) opts.push({ title: 'As framed', shot: 'wide', rule: 'center', box: { x: 0, y: 0, w: 1, h: 1 }, crop: { cx: 0.5, cy: 0.5, k: 1 }, camera_height: 'chest', tilt: 'level', tip: 'Hold steady.', why: 'Keeps the whole scene.' });
  const f = p.filter && byId(p.filter.id).id !== 'original' ? p.filter : { id: 'clean_natural', strength: 0.8, why: 'A clean, natural look.' };
  return {
    source,
    scene: p.scene || { category: 'scene', subject: 'the scene', light: '' },
    distance: p.distance || { action: 'ok', meters: 0, tip: '' },
    options: opts,
    best: clamp(p.best | 0, 0, opts.length - 1),
    filter: { id: f.id, strength: clamp(+f.strength || 0.85, 0.4, 1), why: f.why || '' },
  };
}

// ---------- on-device fallback ----------
export function planOnDevice(vis) {
  const cat = vis.category();
  const s = vis.stats || { luma: 0.5, contrast: 0.6, warmth: 0, sat: 0.3, green: 0, skyTop: 0 };
  const filter = pickFilter(cat, s);
  const p = vis.person;
  const options = [];
  const box = (cx, cy, k, title, shot, rule, why, tip = 'Hold the phone at chest height, level.', h = 'chest', tilt = 'level') =>
    options.push({ title, shot, rule, box: { x: cx - k / 2, y: cy - k / 2, w: k, h: k }, camera_height: h, tilt, tip, why });

  if (cat === 'portrait' && p) {
    const b = p.box;
    const side = p.facing === 'right' ? 'left' : p.facing === 'left' ? 'right' : (p.cx < 0.5 ? 'left' : 'right');
    const thirdX = side === 'left' ? 1 / 3 : 2 / 3;
    const Side = side === 'left' ? 'left' : 'right';
    // estimate full body height from what is visible (head top = b.y)
    const visFrac = { full_body: 1, three_quarter: 0.75, half_body: 0.55, close_up: 0.3, face: 0.15 }[p.shot] || 1;
    const Hb = b.h / visFrac;
    // classic portrait cuts: fraction of the body from the head down
    const cut = (frac, title, shot, rule, why, tip, h, tilt) => {
      const k = clamp((frac * Hb) / 0.87, 1 / 3, 1); // 8% headroom, 5% below the cut
      const cx = rule === 'center' ? p.cx : p.cx + (0.5 - thirdX) * k;
      box(cx, b.y - 0.08 * k + k / 2, k, title, shot, rule, why, tip, h, tilt);
    };
    if (visFrac >= 0.75) cut(0.86, `9/10 body, ${Side} third`, 'nine_tenths', `thirds_${side}`,
      'Cutting at mid-calf lengthens the legs, with space on the side they face.', 'Lower the phone to waist height, tilt up slightly.', 'waist', 'up');
    if (visFrac >= 0.55) cut(0.62, `7/10 body, ${Side} third`, 'seven_tenths', `thirds_${side}`,
      'A mid-thigh cut keeps the outfit while the face stays the focus.', 'Hold at chest height, level.', 'chest', 'level');
    cut(0.47, 'Half body, centred', 'half_body', 'center',
      'A centred, closer frame feels direct and intimate.', 'Hold at eye level.', 'eye', 'level');
  } else if (cat === 'food' || cat === 'pet' || cat === 'object') {
    const sub = vis.mainSubject();
    const b = sub ? sub.box : { x: 0.3, y: 0.35, w: 0.4, h: 0.3 };
    const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
    const k = clamp(Math.max(b.w, b.h) / 0.62, 0.35, 1);
    box(cx, cy, k, 'Hero, centred', 'detail', 'center', 'Centring the subject makes it the undeniable hero.', cat === 'food' ? 'Hold at a 45° angle above the table.' : 'Get down to its eye level.', cat === 'food' ? 'high' : 'low', 'down');
    const k2 = clamp(k * 1.25, 0.4, 1);
    box(cx + k2 / 6, cy - k2 / 12, k2, 'Off-centre with space', 'wide', 'thirds_left', 'Negative space around the subject adds calm and context.');
    const k3 = clamp(k * 0.65, 1 / 3, 1);
    box(cx, cy, k3, 'Close detail', 'detail', 'center', 'A tight crop shows texture and detail.', cat === 'food' ? 'Shoot straight down for flat plates.' : 'Move a little closer, keep it sharp.', cat === 'food' ? 'overhead' : 'chest');
  } else {
    const sky = s.skyTop >= 0.7;
    box(0.5, 0.5, 1, sky ? 'Horizon on lower third' : 'Wide, balanced', 'wide', sky ? 'low_horizon' : 'center',
      sky ? 'Giving the sky two-thirds of the frame emphasises space and light.' : 'A wide, level frame keeps the whole scene in balance.', 'Keep the phone perfectly level.');
    box(0.5, 0.5, 0.82, 'Centred symmetry', 'wide', 'symmetry', 'A centred, symmetrical frame suits strong lines and buildings.', 'Stand square to the scene, phone level.');
    let best = [0.5, 0.5];
    if (vis.edges.length) { const e = vis.edges.slice(0, 30); best = [e.reduce((a, q) => a + q[0], 0) / e.length, e.reduce((a, q) => a + q[1], 0) / e.length]; }
    box(clamp(best[0] + 0.1, 0.28, 0.72), clamp(best[1], 0.3, 0.7), 0.6, 'Detail on a third', 'detail', 'thirds_left', 'Zooming into the busiest area turns it into a clear subject.');
  }
  const dist = { action: 'ok', meters: 0, tip: '' };
  if (p && p.dist) {
    if (!p.feet && p.dist < 1.6 && cat === 'portrait') Object.assign(dist, { action: 'step_back', meters: +(2.0 - p.dist).toFixed(1), tip: 'Give them more space so there are more ways to frame.' });
    else if (p.dist > 5) Object.assign(dist, { action: 'step_closer', meters: +(p.dist - 3.5).toFixed(1), tip: 'Get closer so they stand out from the background.' });
  }
  const what = { portrait: 'the person', food: 'the food', landscape: 'the view', architecture: 'the building', street: 'the street', pet: 'your pet', interior: 'the room' }[cat] || 'the scene';
  return normalisePlan({ scene: { category: cat, subject: what, light: '' }, distance: dist, options, best: 0, filter }, 'device');
}
