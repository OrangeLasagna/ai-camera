// Filter presets. Every value is a shader uniform (see gl.js).
// Families: ccd, film, street, clean.

const BASE = {
  exp: 0, con: 1, sat: 1, vib: 0, temp: 0, tint: 0, fade: 0, hi: 0, sh: 0,
  curve: 0, mono: 0, monoW: [0.3, 0.59, 0.11], grain: 0, chroma: 0, vig: 0,
  glow: 0, glowTh: 0.7, hal: 0, split: 0, shCol: [0, 0, 0], hiCol: [0, 0, 0],
  mix: [1, 0, 0, 0, 1, 0, 0, 0, 1],
};

const P = (o) => ({ ...BASE, ...o });

export const FAMILIES = [
  { id: 'all', name: 'All' },
  { id: 'ccd', name: 'CCD' },
  { id: 'film', name: 'Film' },
  { id: 'street', name: 'Street' },
  { id: 'clean', name: 'Clean' },
];

export const FILTERS = [
  {
    id: 'original', name: 'Original', family: 'clean', swatch: ['#8a8a8a', '#d9d9d9'],
    look: 'no filter', params: P({}),
  },
  {
    id: 'ccd_glow', name: 'CCD Glow', family: 'ccd', swatch: ['#9fb6d9', '#f1d9e6'],
    look: 'cool retro digicam: soft highlight glow, gentle magenta, fine digital noise; flattering on faces and overcast light',
    params: P({ exp: 0.1, con: 1.04, sat: 0.92, vib: 0.1, temp: -0.35, tint: 0.22, fade: 0.04, hi: 0.3, sh: 0.1,
      glow: 0.38, glowTh: 0.6, grain: 0.025, chroma: 0.03, vig: 0.1, split: 0.6,
      shCol: [-0.01, 0, 0.03], hiCol: [0.03, 0, 0.02] }),
  },
  {
    id: 'ccd_sunset', name: 'CCD Sunset', family: 'ccd', swatch: ['#f2a65a', '#f6dcc0'],
    look: 'warm 2000s digicam: golden cast, warm glow around highlights, light noise; great for golden hour and nostalgic street portraits',
    params: P({ exp: 0.05, con: 1.1, sat: 1.05, temp: 0.35, tint: 0.1, fade: 0.03, hi: 0.2,
      glow: 0.28, glowTh: 0.6, hal: 0.5, grain: 0.03, chroma: 0.04, vig: 0.15 }),
  },
  {
    id: 'phone_2013', name: 'Phone 2013', family: 'ccd', swatch: ['#7d8f86', '#e9e2d2'],
    look: 'early-2010s smartphone: soft light, faint colour grain, slightly washed greenish tones; quiet and nostalgic, made for moody window-light portraits and cafés',
    params: P({ exp: 0.04, con: 0.9, sat: 0.9, temp: 0.08, tint: -0.06, fade: 0.07, hi: 0.25, sh: -0.02,
      glow: 0.2, glowTh: 0.65, grain: 0.03, chroma: 0.05, vig: 0.12, split: 0.6,
      shCol: [0, 0.015, 0.01], hiCol: [0.025, 0.02, 0], mix: [0.97, 0.03, 0, 0.02, 0.96, 0.02, 0, 0.04, 0.96] }),
  },
  {
    id: 'film_portrait', name: 'Portrait 400', family: 'film', swatch: ['#e3b48f', '#f4e7d6'],
    look: 'portrait colour negative film: creamy skin tones, soft contrast, warm highlights, fine grain',
    params: P({ exp: 0.05, con: 0.95, sat: 0.88, vib: 0.15, temp: 0.15, tint: 0.05, fade: 0.05, hi: 0.25, sh: 0.15,
      split: 0.5, shCol: [0, 0.01, 0.02], hiCol: [0.03, 0.015, -0.01], grain: 0.05,
      mix: [1.02, -0.01, -0.01, 0, 1, 0, -0.02, 0.02, 1] }),
  },
  {
    id: 'film_fresh', name: 'Fresh 400', family: 'film', swatch: ['#8fc2b0', '#eef3e6'],
    look: 'airy pastel film: cyan-green shadows, soft pastel highlights, low contrast; lovely with greenery and overcast days',
    params: P({ exp: 0.08, con: 0.94, sat: 0.9, temp: -0.1, tint: -0.08, fade: 0.06, hi: 0.2,
      split: 0.7, shCol: [-0.02, 0.02, 0.03], hiCol: [0.02, 0.01, 0], grain: 0.05 }),
  },
  {
    id: 'film_gold', name: 'Gold 200', family: 'film', swatch: ['#e9b83c', '#f7e2a6'],
    look: 'sunny consumer film: warm golden saturation, punchy reds and yellows, visible grain; great for food and sunny travel',
    params: P({ con: 1.08, sat: 1.12, vib: 0.1, temp: 0.3, fade: 0.03,
      split: 0.6, shCol: [0.01, 0, -0.01], hiCol: [0.04, 0.02, -0.02], grain: 0.06, vig: 0.12 }),
  },
  {
    id: 'film_tungsten', name: 'Cine 800T', family: 'film', swatch: ['#3f6fa3', '#e0614b'],
    look: 'tungsten cinema film: cool teal night tones, red halation around lights, heavier grain; made for night, neon and dim interiors',
    params: P({ con: 1.05, sat: 0.95, temp: -0.45, tint: 0.05, fade: 0.04, glow: 0.32, glowTh: 0.7, hal: 1,
      split: 0.8, shCol: [-0.02, 0.01, 0.04], hiCol: [0.03, 0.01, -0.02], grain: 0.07 }),
  },
  {
    id: 'street_pos', name: 'Street Positive', family: 'street', swatch: ['#c8372d', '#1f3f6e'],
    look: 'compact street camera positive film: deep contrast, rich saturated colour, dark vignette',
    params: P({ con: 1.22, sat: 1.18, vib: 0.1, curve: 0.4, temp: 0.05, sh: -0.05, hi: 0.15, vig: 0.25, grain: 0.04,
      split: 0.4, shCol: [0, 0, 0.02], hiCol: [0.02, 0.01, 0] }),
  },
  {
    id: 'street_mono', name: 'Street Mono', family: 'street', swatch: ['#111111', '#e8e8e8'],
    look: 'high-contrast black and white: hard blacks, gritty grain; for graphic light, shadows and architecture',
    params: P({ mono: 1, monoW: [0.42, 0.48, 0.1], con: 1.32, curve: 0.5, grain: 0.09, vig: 0.3 }),
  },
  {
    id: 'clean_natural', name: 'Natural', family: 'clean', swatch: ['#9cc0e6', '#f4efe6'],
    look: 'true-to-life: slight clarity, protected highlights, gentle vibrance',
    params: P({ exp: 0.03, con: 1.03, sat: 1.02, vib: 0.12, hi: 0.2, sh: 0.1 }),
  },
  {
    id: 'clean_haze', name: 'Blue Haze', family: 'clean', swatch: ['#a9c6e8', '#f2f6fb'],
    look: 'bright airy daily look: cool clean whites, soft contrast, faint glow; good for bright portraits, beaches and minimal interiors',
    params: P({ exp: 0.12, con: 0.92, sat: 0.86, temp: -0.2, fade: 0.07, hi: 0.3, glow: 0.12, glowTh: 0.75,
      split: 0.6, shCol: [-0.01, 0, 0.03], hiCol: [0, 0.01, 0.02] }),
  },
  {
    id: 'clean_cafe', name: 'Café Warm', family: 'clean', swatch: ['#c98a4b', '#f3e2cc'],
    look: 'warm appetising look: cosy warmth, lifted shadows, richer colour; for food, coffee and café interiors',
    params: P({ exp: 0.06, con: 1.05, sat: 1.08, vib: 0.2, temp: 0.25, tint: 0.03, sh: 0.15, hi: 0.15, vig: 0.1, fade: 0.02 }),
  },
  {
    id: 'clean_crisp', name: 'Crisp Air', family: 'clean', swatch: ['#3e8ed0', '#d8ecf7'],
    look: 'crisp landscape look: clear blue skies, recovered highlights, open shadows, strong vibrance',
    params: P({ con: 1.12, sat: 1.08, vib: 0.3, temp: -0.05, hi: 0.35, sh: 0.2, curve: 0.2, vig: 0.05 }),
  },
];

export const byId = (id) => FILTERS.find((f) => f.id === id) || FILTERS[0];

// ---------- On-device filter choice ----------
// stats: { luma, contrast, warmth, sat, green, skyTop }
// category: portrait | food | landscape | architecture | street | pet | interior | object | scene
export function pickFilter(category, s) {
  const night = s.luma < 0.24;
  const warm = s.warmth > 0.05;
  const cool = s.warmth < -0.02;
  const flat = s.contrast < 0.45;
  const bright = s.luma > 0.58;
  const green = s.green > 0.04;
  const what = {
    portrait: 'the person', food: 'the food', landscape: 'the view', architecture: 'the building',
    street: 'the street scene', pet: 'your pet', interior: 'the room', object: 'the subject', scene: 'the scene',
  }[category] || 'the scene';
  const light = night ? 'low light' : warm ? 'warm light' : bright ? 'bright light' : flat ? 'soft, flat light' : 'this light';

  let id, why;
  if (night) {
    if (category === 'food') { id = 'clean_cafe'; why = `Warm, cosy tones keep ${what} appetising in ${light}.`; }
    else { id = 'film_tungsten'; why = `Cinematic teal tones and glowing lights suit ${what} in ${light}.`; }
  } else if (category === 'portrait' || category === 'pet') {
    if (s.luma < 0.38) { id = 'phone_2013'; why = `Soft light and faint colour grain give ${what} a quiet, old-phone feel.`; }
    else if (warm && s.luma > 0.45) { id = 'film_portrait'; why = `Creamy skin tones and soft contrast flatter ${what} in ${light}.`; }
    else if (green) { id = 'film_fresh'; why = `Pastel greens and soft shadows give ${what} an airy film feel.`; }
    else if (s.luma > 0.7) { id = 'clean_haze'; why = `A clean, airy look keeps ${what} fresh in ${light}.`; }
    else { id = 'ccd_glow'; why = `A soft glow for ${what}, keeping detail with a retro digicam feel.`; }
  } else if (category === 'food') {
    if (bright) { id = 'film_gold'; why = `Golden film colour makes ${what} look sunny and rich.`; }
    else { id = 'clean_cafe'; why = `Warmth and lifted shadows make ${what} look inviting.`; }
  } else if (category === 'landscape') {
    if (warm) { id = 'film_gold'; why = `Golden film tones enrich ${what} in ${light}.`; }
    else if (flat) { id = 'film_fresh'; why = `Soft pastel film colour suits ${what} in ${light}.`; }
    else { id = 'clean_crisp'; why = `Clear skies and open shadows bring out ${what}.`; }
  } else if (category === 'architecture' || category === 'street') {
    if (s.sat < 0.18 && !flat) { id = 'street_mono'; why = `Hard black-and-white contrast makes the lines of ${what} graphic.`; }
    else { id = 'street_pos'; why = `Deep contrast and rich colour give ${what} a punchy street look.`; }
  } else if (category === 'interior') {
    id = warm ? 'clean_cafe' : 'clean_haze'; why = `A ${warm ? 'warm, cosy' : 'bright, clean'} look suits ${what}.`;
  } else {
    id = cool ? 'clean_haze' : 'clean_natural'; why = `A clean, true-to-life look suits ${what} in ${light}.`;
  }
  return { id, strength: 0.85, why };
}
