// Scenes for Gome World. Each scene is { dur, w, h, draw(t) } where draw returns SVG markup for time t (seconds).
// Everything is a pure function of t, so frames can be rendered in any order.

const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const lerp = (a, b, k) => a + (b - a) * k;
const seg = (t, a, b) => clamp((t - a) / (b - a));           // 0..1 progress through [a,b]
const ease = (k) => k * k * (3 - 2 * k);                      // smoothstep
const easeOut = (k) => 1 - Math.pow(1 - k, 3);
const easeIn = (k) => k * k * k;
const back = (k) => { const c1 = 1.70158, c3 = c1 + 1; return 1 + c3 * Math.pow(k - 1, 3) + c1 * Math.pow(k - 1, 2); };
const pop = (t, t0, d = 0.4) => (t < t0 ? 0 : back(seg(t, t0, t0 + d)));
const bump = (t, a, b) => Math.sin(Math.PI * seg(t, a, b));   // 0 → 1 → 0 across [a,b]
const TAU = Math.PI * 2;
// natural blinking: closes briefly at the given times
const blinks = (t, times) => Math.max(0, ...times.map(b => bump(t, b, b + 0.16)));

const FONT = `font-family="Fredoka, sans-serif"`;
function txt(s, x, y, size, o = {}) {
  const { fill = '#fff', stroke = '#5B3A29', sw = size * 0.17, rot = 0, scale = 1, opacity = 1, weight = 700 } = o;
  if (scale <= 0.001 || opacity <= 0.001) return '';
  return `<g transform="translate(${x},${y}) rotate(${rot}) scale(${scale})" opacity="${opacity}">
    <text ${FONT} font-size="${size}" font-weight="${weight}" text-anchor="middle" dominant-baseline="central" letter-spacing="${size * 0.035}"
      fill="${fill}" stroke="${stroke}" stroke-width="${sw}" stroke-linejoin="round" paint-order="stroke">${s}</text></g>`;
}
const heart = (x, y, s, rot = 0, fill = '#FF7C8E', opacity = 1) => s <= 0 ? '' :
  `<path transform="translate(${x},${y}) rotate(${rot}) scale(${s})" opacity="${opacity}" fill="${fill}"
    d="M0,14 C-34,-10 -22,-36 0,-18 C22,-36 34,-10 0,14Z"/>`;
const sparkle = (x, y, s, fill = '#fff', opacity = 1) => s <= 0 ? '' :
  `<path transform="translate(${x},${y}) scale(${s})" opacity="${opacity}" fill="${fill}"
    d="M0,-20 Q3,-3 20,0 Q3,3 0,20 Q-3,3 -20,0 Q-3,-3 0,-20Z"/>`;
const cloud = (x, y, s, opacity = 0.9) =>
  `<g transform="translate(${x},${y}) scale(${s})" fill="#fff" opacity="${opacity}">
    <ellipse cx="0" cy="0" rx="90" ry="42"/><circle cx="-45" cy="-22" r="40"/><circle cx="10" cy="-40" r="52"/><circle cx="60" cy="-14" r="34"/></g>`;
const flower = (x, y, c, s = 1) =>
  `<g transform="translate(${x},${y}) scale(${s})">${[0, 72, 144, 216, 288].map(a => `<circle cx="0" cy="-11" r="9" fill="${c}" transform="rotate(${a})"/>`).join('')}<circle r="7" fill="#FFE27A"/></g>`;
const bg = (w, h, top, bottom) =>
  `<defs><linearGradient id="gBg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${top}"/><stop offset="1" stop-color="${bottom}"/></linearGradient></defs>
   <rect width="${w}" height="${h}" fill="url(#gBg)"/>`;
// floating hearts that rise and fade from a start time
const risingHearts = (t, t0, list) => list.map(([x, y, s, delay, rot]) => {
  const k = seg(t, t0 + delay, t0 + delay + 1.3);
  if (k <= 0 || k >= 1) return '';
  return heart(x + Math.sin(k * 5 + x) * 18, y - k * 260, s * Math.min(1, k * 5), rot, '#FF7C8E', 1 - easeIn(k));
}).join('');
const logo = (t, t0, y, sub) => {
  const k = pop(t, t0);
  return txt('GOME WORLD', 540, y, 124, { fill: '#FFF6E6', stroke: '#8F5B3A', scale: k, rot: -3 }) +
    (sub ? txt(sub, 540, y + 118, 50, { fill: '#8F5B3A', stroke: '#FFF6E6', sw: 12, scale: pop(t, t0 + 0.25), weight: 600 }) : '');
};

const SCENES = {};

// ───────────────────────── 1. hello ─────────────────────────
SCENES.hello = {
  dur: 7, w: 1080, h: 1920,
  draw(t) {
    const G0 = 1400;
    // drop in, squash, settle
    const fall = easeIn(seg(t, 0.15, 0.6));
    let y = lerp(-500, G0, fall);
    const land = bump(t, 0.6, 0.95);
    let sx = 1 + 0.16 * land, sy = 1 - 0.2 * land;
    if (t < 0.6) { sx = 0.94; sy = 1.08; }
    // two happy hops
    const hop = Math.abs(Math.sin(Math.PI * seg(t, 4.3, 5.7) * 2));
    y -= hop * 150;
    const hopping = t > 4.3 && t < 5.7;
    if (hopping) { sx = 1 - 0.05 * hop + 0.08 * (1 - hop); sy = 1 + 0.07 * hop - 0.08 * (1 - hop); }
    // idle breathing
    sy *= 1 + 0.012 * Math.sin(t * TAU / 1.6);

    const waving = ease(seg(t, 1.7, 2.1)) * (1 - ease(seg(t, 3.9, 4.25)));
    const armR = hopping ? 118 * bump(t, 4.25, 5.8) : waving * (128 + 20 * Math.sin((t - 1.7) * TAU * 2.6));
    const armL = hopping ? 118 * bump(t, 4.25, 5.8) : 6 * Math.sin(t * 2);
    const look = t > 0.95 && t < 1.7 ? Math.sin(seg(t, 0.95, 1.7) * TAU) * 14 : 0;
    const eyes = hopping || t > 5.7 && t < 6.2 ? 'happy' : 'open';

    const bear = gome({
      x: 540, y, groundY: G0, scale: 1.18, sx, sy,
      rot: hopping ? Math.sin(seg(t, 4.3, 5.7) * TAU * 2) * 4 : 0,
      headTilt: waving * 6 + (t > 6 ? 4 * Math.sin((t - 6) * 3) : 0),
      armR, armL, armRFront: true, armLFront: hopping,
      eyes, blink: blinks(t, [1.05, 3.2, 6.45]), lookX: look,
      mouth: Math.max(waving * 0.75, hopping ? 0.9 : 0, land * 0.6),
      blush: 1,
    });

    return bg(1080, 1920, '#FFF3DF', '#FFD9C2') +
      cloud(210 + 26 * Math.sin(t * TAU / 7), 520, 1.25) +
      cloud(900 - 22 * Math.sin(t * TAU / 7), 760, 0.9, 0.8) +
      cloud(820 + 18 * Math.sin(t * TAU / 7 + 1), 300, 0.7, 0.7) +
      `<ellipse cx="540" cy="1990" rx="1000" ry="660" fill="#C5E6B8"/>
       <ellipse cx="540" cy="2060" rx="1000" ry="660" fill="#B4DCA6"/>` +
      flower(130, 1500, '#FFB3C1') + flower(960, 1470, '#fff', 1.1) + flower(250, 1680, '#fff', 0.9) +
      flower(840, 1700, '#FFB3C1', 1.2) + flower(60, 1760, '#FFD1A6') + flower(1010, 1800, '#FFD1A6', 0.9) +
      // landing dust
      (t > 0.6 && t < 1.1 ? [-1, 1].map(s => `<circle cx="${540 + s * (260 + 160 * seg(t, 0.6, 1.1))}" cy="${G0 - 10 - 40 * bump(t, 0.6, 1.1)}" r="${34 * (1 - seg(t, 0.6, 1.1))}" fill="#fff" opacity="0.8"/>`).join('') : '') +
      bear +
      risingHearts(t, 4.4, [[250, 900, 2.2, 0, -14], [840, 860, 2.8, 0.25, 12], [180, 1150, 1.6, 0.5, 8], [900, 1120, 1.9, 0.7, -8], [540, 640, 2.4, 0.9, 0]]) +
      (t < 4.2 ? txt("hi, i'm Gome!", 540, 420, 118, { fill: '#FFF6E6', stroke: '#8F5B3A', scale: pop(t, 1.85) * (1 - ease(seg(t, 3.9, 4.2))), rot: -4 + 2 * Math.sin(t * 3) }) : '') +
      logo(t, 5.75, 330, 'a small bear with big feelings');
  },
};

// ───────────────────────── 2. honey ─────────────────────────
SCENES.honey = {
  dur: 8, w: 1080, h: 1920,
  draw(t) {
    const G0 = 1400, JX = 830;
    const walk = seg(t, 0, 2.0), near = ease(seg(t, 2.9, 3.5));
    const walking = t < 2.0 || (t > 2.9 && t < 3.5);
    const x = lerp(-300, 330, walk) + near * 90;
    const step = Math.sin(t * TAU * 2.4);
    const jump = bump(t, 2.1, 2.5);
    const wiggle = t > 6.2 ? Math.sin((t - 6.2) * TAU * 1.8) * 6 * (1 - seg(t, 7.6, 8)) : 0;
    // eating: three scoops between 3.6 and 6.2 (0 = paw in jar, 1 = paw at mouth)
    const eatT = (t - 3.6) / (2.6 / 3);
    const eating = t >= 3.6 && t < 6.2;
    const cyc = eatT - Math.floor(eatT);
    const toMouth = eating ? ease(seg(cyc, 0.15, 0.5)) * (1 - ease(seg(cyc, 0.85, 1))) : 0;
    const reach = ease(seg(t, 3.3, 3.6)) * (1 - ease(seg(t, 6.2, 6.5)));
    const armR = reach * lerp(72, -138, toMouth);
    const armRShift = [reach * lerp(10, -78, toMouth), reach * lerp(0, -52, toMouth)];
    const chew = eating && toMouth > 0.9 ? 0.5 + 0.4 * Math.sin(t * TAU * 5) : 0;
    const happy = (eating && toMouth > 0.6) || t > 6.2;

    const bear = gome({
      x, y: G0 - jump * 70 - (walking ? Math.abs(step) * 22 : 0), groundY: G0, scale: 1.12,
      rot: (walking ? step * 6 : 0) + wiggle,
      sx: 1 + 0.02 * Math.sin(t * TAU / 1.4), sy: 1 - 0.02 * Math.sin(t * TAU / 1.4) + 0.05 * jump,
      headTilt: reach * lerp(5, -4, toMouth) + wiggle * 0.6,
      armR, armRShift, armRFront: true,
      armL: walking ? step * 14 : (t > 6.2 ? 100 * ease(seg(t, 6.2, 6.5)) * (1 - seg(t, 7.6, 8)) : 0),
      eyes: happy ? 'happy' : (t > 2.0 && t < 3.6 ? 'sparkle' : 'open'),
      blink: blinks(t, [0.9, 3.05]), lookX: t < 3.6 ? 12 : 6, lookY: eating && !happy ? 8 : 0,
      mouth: Math.max(jump * 0.9, chew, t > 6.2 ? 0.8 : 0, t > 2.5 && t < 3.6 ? 0.35 : 0),
      honeyPaw: eating && cyc > 0.1 && cyc < 0.62,
      honeyCheek: t > 4.3,
    });

    const jar = `<g transform="translate(${JX},${G0})">
      <ellipse cx="0" cy="4" rx="150" ry="22" fill="#000" opacity="0.12"/>
      <path d="M-105,-250 Q-128,-250 -128,-215 L-128,-40 Q-128,0 -88,0 L88,0 Q128,0 128,-40 L128,-215 Q128,-250 105,-250Z" fill="#FFC64A" stroke="#C7811C" stroke-width="7"/>
      <path d="M-128,-170 Q-60,-140 0,-172 Q60,-204 128,-170 L128,-215 Q128,-250 105,-250 L-105,-250 Q-128,-250 -128,-215Z" fill="#FFE08A" opacity="0.9"/>
      <rect x="-118" y="-292" width="236" height="50" rx="20" fill="#F7EEDC" stroke="#C7A56A" stroke-width="7"/>
      <path d="M-70,-242 q0,58 18,58 q18,0 14,-30 q-2,-22 16,-28Z" fill="#F5A623"/>
      <rect x="-84" y="-140" width="168" height="84" rx="14" fill="#FFF6E6" stroke="#C7811C" stroke-width="5"/>
      <rect x="-104" y="-232" width="20" height="150" rx="10" fill="#fff" opacity="0.45"/>
    </g>` + txt('HONEY', JX, G0 - 98, 44, { fill: '#C7811C', stroke: 'none', sw: 0 });

    const bang = pop(t, 2.05, 0.3) * (1 - seg(t, 2.8, 3.0));
    return bg(1080, 1920, '#FFF7D6', '#FFE39A') +
      [[160, 600, 1.4, 0], [930, 420, 1.1, 1], [760, 1000, 0.9, 2], [120, 1080, 1, 3], [520, 760, 0.8, 4]]
        .map(([sxp, syp, s, ph]) => sparkle(sxp, syp + 14 * Math.sin(t * TAU / 4 + ph), s * (1 + 0.3 * Math.sin(t * TAU / 2 + ph * 2)), '#fff', 0.85)).join('') +
      `<ellipse cx="540" cy="2080" rx="1100" ry="720" fill="#FFF3CC"/>` +
      jar + bear +
      txt('!', x + 340, G0 - 720, 190, { fill: '#FF7C8E', stroke: '#fff', sw: 26, scale: bang, rot: 10 }) +
      risingHearts(t, 6.25, [[x - 240, 900, 2.2, 0, -12], [x + 300, 840, 2.6, 0.2, 10], [x + 20, 640, 2, 0.45, 0], [x - 180, 1150, 1.5, 0.6, 6]]) +
      txt('POV: Gome found', 540, 270, 92, { fill: '#FFF6E6', stroke: '#8F5B3A', scale: pop(t, 0.3) * (1 - ease(seg(t, 6.0, 6.2))) }) +
      txt('the honey', 540, 380, 92, { fill: '#FFD45A', stroke: '#8F5B3A', scale: pop(t, 0.5) * (1 - ease(seg(t, 6.0, 6.2))) }) +
      txt('honey = happy', 540, 330, 110, { fill: '#FFF6E6', stroke: '#8F5B3A', scale: pop(t, 6.3), rot: -3 + 2 * Math.sin(t * 4) });
  },
};

// ───────────────────────── 3. sleepy ─────────────────────────
SCENES.sleepy = {
  dur: 8, w: 1080, h: 1920,
  draw(t) {
    const G0 = 1450;
    const yawn = bump(t, 1.4, 3.4);
    const yawnBig = ease(clamp(yawn * 1.4));
    const drowse = ease(seg(t, 3.5, 4.6));
    const jerk = bump(t, 4.6, 5.0);                 // nods off, startles awake once
    const asleep = ease(seg(t, 5.1, 5.7));
    const breath = Math.sin((t - 5.5) * TAU / 2.4);
    const nod = Math.max(drowse * (1 - seg(t, 4.6, 4.75)), asleep);

    const bear = gome({
      x: 540, y: G0, scale: 1.08,
      sx: 1 - 0.02 * yawnBig - asleep * 0.018 * breath, sy: 1 + 0.035 * yawnBig + asleep * 0.022 * breath,
      rot: 2 * Math.sin(t * TAU / 4) * (1 - asleep) + asleep * 3,
      headTilt: -7 * yawnBig + nod * 11 - jerk * 6,
      headY: nod * 16 - jerk * 10,
      armL: 122 * yawnBig, armR: 112 * yawnBig,
      eyes: yawnBig > 0.35 || asleep > 0.5 ? 'sleep' : 'open',
      blink: Math.max(0.42 + 0.1 * Math.sin(t * 2), drowse * (1 - jerk) * 0.95, blinks(t, [0.6])) * (1 - jerk * 0.9),
      mouth: yawnBig * 1.25 + (asleep > 0.9 ? 0.18 + 0.08 * breath : 0),
      hat: 'nightcap', blush: 0.9,
    });

    const stars = [[120, 260, 1.2, 0], [330, 520, 0.8, 1.3], [560, 240, 1, 2.1], [760, 640, 0.7, 0.5], [960, 780, 1.1, 2.8], [90, 820, 0.9, 1.9], [420, 860, 0.6, 3.3], [660, 420, 0.5, 4], [240, 1050, 0.7, 0.9], [900, 1060, 0.8, 2.4]]
      .map(([x, y, s, ph]) => sparkle(x, y, s * (0.75 + 0.35 * Math.sin(t * TAU / 2 + ph)), '#FFF3B8', 0.55 + 0.4 * Math.sin(t * TAU / 2 + ph))).join('');
    const zs = [0, 1, 2].map(i => {
      const k = ((t - 5.6) / 2.4 + i / 3) % 1;
      if (t < 5.6 + i * 0.8) return '';
      return txt('z', 800 + k * 130 + 20 * Math.sin(k * 6), 800 - k * 330, 70 + k * 70,
        { fill: '#FFF6E6', stroke: '#4B4A8C', sw: 14, opacity: Math.sin(Math.PI * k), rot: -12 + k * 20 });
    }).join('');
    const tear = yawn > 0.6 && t > 2.2 ? `<ellipse cx="${650}" cy="${G0 - 520 + 60 * seg(t, 2.2, 3.3)}" rx="9" ry="13" fill="#BFE4FF" opacity="${1 - seg(t, 2.9, 3.3)}"/>` : '';

    return bg(1080, 1920, '#262A5E', '#5A4A8A') + stars +
      `<circle cx="900" cy="230" r="100" fill="#FFF3B8"/><circle cx="858" cy="205" r="88" fill="#272B60"/>
       <circle cx="900" cy="230" r="160" fill="#FFF3B8" opacity="${0.07 + 0.02 * Math.sin(t * TAU / 4)}"/>
       <ellipse cx="540" cy="2040" rx="1050" ry="700" fill="#3B3A78"/>
       <ellipse cx="540" cy="2110" rx="1050" ry="700" fill="#33326C"/>` +
      bear + tear + zs +
      txt('me after doing', 540, 370, 88, { fill: '#FFF6E6', stroke: '#33326C', scale: pop(t, 0.25) * (1 - ease(seg(t, 4.9, 5.1))) }) +
      txt('one (1) task', 540, 475, 88, { fill: '#FFD45A', stroke: '#33326C', scale: pop(t, 0.45) * (1 - ease(seg(t, 4.9, 5.1))) }) +
      txt('goodnight', 540, 370, 120, { fill: '#FFF6E6', stroke: '#33326C', scale: pop(t, 5.9), rot: -4 }) +
      txt('from Gome World', 540, 490, 56, { fill: '#FFD45A', stroke: '#33326C', sw: 12, scale: pop(t, 6.15), weight: 600 });
  },
};

// ───────────────────────── character sheet (still) ─────────────────────────
SCENES.sheet = {
  dur: 0, w: 2400, h: 1500,
  draw() {
    const cell = (i, label, pose) => {
      const x = 1220 + (i % 3) * 430, y = 560 + Math.floor(i / 3) * 520;
      return gome(Object.assign({ x, y, scale: 0.5 }, pose)).replace(/id="gFur"/g, 'id="gFur"') +
        txt(label, x, y + 60, 40, { fill: '#8F5B3A', stroke: 'none', sw: 0, weight: 600 });
    };
    const sw = (i, c, name) => `<rect x="${130 + i * 150}" y="1290" width="120" height="120" rx="28" fill="${c}" stroke="#8F5B3A" stroke-width="4"/>` +
      txt(name, 190 + i * 150, 1440, 26, { fill: '#8F5B3A', stroke: 'none', sw: 0, weight: 500 });
    return bg(2400, 1500, '#FFF6E6', '#FFE9D2') +
      txt('GOME', 500, 140, 150, { fill: '#FFF6E6', stroke: '#8F5B3A' }) +
      txt('of Gome World', 500, 250, 52, { fill: '#8F5B3A', stroke: 'none', sw: 0, weight: 600 }) +
      gome({ x: 500, y: 1180, scale: 1.12, armR: 130, armRFront: true, mouth: 0.6, headTilt: 5 }) +
      cell(0, 'hello', {}) + cell(1, 'happy', { eyes: 'happy', mouth: 0.8, armL: 115, armR: 115 }) +
      cell(2, 'ooh!', { eyes: 'sparkle', mouth: 0.4 }) +
      cell(3, 'sleepy', { eyes: 'sleep', hat: 'nightcap', headTilt: 9, mouth: 0.15 }) +
      cell(4, 'snack', { eyes: 'happy', armR: -138, armRShift: [-78, -52], armRFront: true, honeyPaw: true, honeyCheek: true, mouth: 0.5 }) +
      cell(5, 'hmm', { blink: 0.25, lookX: 12, lookY: -4, headTilt: -6 }) +
      sw(0, GOME.fur, 'fur') + sw(1, GOME.cream, 'cream') + sw(2, GOME.ear, 'paw') + sw(3, GOME.cheek, 'blush') + sw(4, GOME.dark, 'eyes') + sw(5, GOME.honey, 'honey');
  },
};
