// Gome — the bear of Gome World.
// One function, gome(pose), returns SVG markup for the character in a given pose.
// Local coordinates: feet rest at the anchor point (pose.x, pose.y); the bear is ~470 wide, ~720 tall at scale 1.

const GOME = {
  fur: '#C8905F',
  furLight: '#D9A476',
  line: '#8F5B3A',
  cream: '#FCEBD2',
  ear: '#F4B9A5',
  dark: '#3B2620',
  cheek: '#FF9C9C',
  honey: '#F5A623',
};

function gome(pose) {
  const p = Object.assign({
    x: 540, y: 1380, scale: 1, rot: 0, sx: 1, sy: 1,
    headTilt: 0, headY: 0,
    armL: 0, armR: 0,            // degrees raised outward from rest (negative swings across the body)
    armLShift: [0, 0], armRShift: [0, 0],
    armLFront: false, armRFront: false,
    eyes: 'open',               // open | happy | sleep | sparkle
    blink: 0,                   // 0 open .. 1 closed (for eyes: open/sparkle)
    lookX: 0, lookY: 0,
    mouth: 0,                   // 0 closed smile .. 1 wide open
    blush: 1,
    hat: null,                  // 'nightcap'
    honeyPaw: false, honeyCheek: false,
    shadow: true,
  }, pose);
  const G = GOME;
  const gy = p.groundY ?? p.y;
  const shS = Math.max(0.45, 1 - Math.max(0, gy - p.y) / 700); // shadow shrinks as the bear leaves the ground
  const st = `stroke="${G.line}" stroke-width="6" stroke-linejoin="round"`;

  const arm = (side) => {
    const s = side === 'L' ? -1 : 1;
    const raise = side === 'L' ? p.armL : p.armR;
    const sh = side === 'L' ? p.armLShift : p.armRShift;
    const ang = -s * (22 + raise);
    const showPad = Math.abs(raise) > 70;
    return `<g transform="translate(${s * 150 + sh[0]},${75 + sh[1]}) rotate(${ang})">
      <rect x="-44" y="-34" width="88" height="178" rx="44" fill="url(#gFur)" ${st}/>
      ${showPad ? `<ellipse cx="0" cy="104" rx="24" ry="22" fill="${G.ear}"/>` : ''}
      ${p.honeyPaw && side === 'R' ? `<path d="M-30,96 Q-34,140 0,146 Q34,140 30,96 Q14,112 0,100 Q-14,112 -30,96Z" fill="${G.honey}"/><ellipse cx="-10" cy="124" rx="6" ry="4" fill="#FFD98A"/>` : ''}
    </g>`;
  };

  const eye = (s) => {
    const cx = s * 96 + p.lookX, cy = -132 + p.lookY;
    if (p.eyes === 'happy')
      return `<path d="M${cx - 22},${cy + 8} Q${cx},${cy - 20} ${cx + 22},${cy + 8}" fill="none" stroke="${G.dark}" stroke-width="9" stroke-linecap="round"/>`;
    if (p.eyes === 'sleep')
      return `<path d="M${cx - 22},${cy - 2} Q${cx},${cy + 16} ${cx + 22},${cy - 2}" fill="none" stroke="${G.dark}" stroke-width="9" stroke-linecap="round"/>`;
    const big = p.eyes === 'sparkle';
    const rx = big ? 24 : 18, ry = (big ? 28 : 22) * Math.max(0.08, 1 - p.blink);
    const hl = p.blink < 0.5
      ? `<circle cx="${cx - 6}" cy="${cy - 8}" r="${big ? 9 : 6.5}" fill="#fff"/>` +
        (big ? `<circle cx="${cx + 8}" cy="${cy + 9}" r="4.5" fill="#fff"/>` : '')
      : '';
    return `<ellipse cx="${cx}" cy="${cy}" rx="${rx}" ry="${ry}" fill="${G.dark}"/>${hl}`;
  };

  const m = Math.max(0, p.mouth);
  const mouth = `
    ${m > 0.05 ? `<ellipse cx="0" cy="${-70 + 10 * m}" rx="${14 + 8 * m}" ry="${20 * m}" fill="#8A3F3F"/>
      <ellipse cx="0" cy="${-70 + 20 * m}" rx="${9 + 5 * m}" ry="${9 * m}" fill="#F08A8A"/>` : ''}
    <path d="M-27,-82 Q-13,-64 0,-80 Q13,-64 27,-82" fill="none" stroke="${G.dark}" stroke-width="6.5" stroke-linecap="round" stroke-linejoin="round"/>`;

  const hat = p.hat === 'nightcap' ? `
    <path d="M-178,-262 Q-90,-470 150,-372 Q262,-322 270,-196 Q210,-262 172,-262 Z" fill="#8EA2F2" stroke="#5E6FC4" stroke-width="6" stroke-linejoin="round"/>
    <path d="M-176,-262 Q0,-352 176,-262" fill="none" stroke="#5E6FC4" stroke-width="56" stroke-linecap="round"/>
    <path d="M-176,-262 Q0,-352 176,-262" fill="none" stroke="#FFF6E6" stroke-width="44" stroke-linecap="round"/>
    <circle cx="270" cy="-186" r="32" fill="#FFF6E6" stroke="#5E6FC4" stroke-width="6"/>` : '';

  const foot = (s) => `<g transform="translate(${s * 108},300)">
      <ellipse rx="70" ry="58" fill="url(#gFur)" ${st}/>
      <ellipse cx="0" cy="10" rx="30" ry="24" fill="${G.ear}"/>
      <circle cx="-26" cy="-22" r="9" fill="${G.ear}"/><circle cx="0" cy="-30" r="9" fill="${G.ear}"/><circle cx="26" cy="-22" r="9" fill="${G.ear}"/>
    </g>`;

  return `
  <defs>
    <radialGradient id="gFur" cx="38%" cy="30%" r="80%">
      <stop offset="0" stop-color="${G.furLight}"/><stop offset="1" stop-color="${G.fur}"/>
    </radialGradient>
  </defs>
  ${p.shadow ? `<ellipse cx="${p.x}" cy="${gy}" rx="${230 * p.scale * shS}" ry="${34 * p.scale * shS}" fill="#000" opacity="0.13"/>` : ''}
  <g transform="translate(${p.x},${p.y}) rotate(${p.rot}) scale(${p.scale * p.sx},${p.scale * p.sy}) translate(0,-352)">
    <ellipse cx="0" cy="155" rx="186" ry="182" fill="url(#gFur)" ${st}/>
    <path d="M-84,82 Q0,168 84,82 Q0,124 -84,82Z" fill="${G.cream}"/>
    ${foot(-1)}${foot(1)}
    ${p.armLFront ? '' : arm('L')}${p.armRFront ? '' : arm('R')}
    <g transform="translate(0,${p.headY}) rotate(${p.headTilt},0,30)">
      ${[-1, 1].map(s => `<circle cx="${s * 172}" cy="-292" r="72" fill="url(#gFur)" ${st}/><circle cx="${s * 168}" cy="-286" r="40" fill="${G.ear}"/>`).join('')}
      <ellipse cx="0" cy="-145" rx="238" ry="196" fill="url(#gFur)" ${st}/>
      ${hat}
      <ellipse cx="-164" cy="-84" rx="36" ry="23" fill="${G.cheek}" opacity="${0.6 * p.blush}"/>
      <ellipse cx="164" cy="-84" rx="36" ry="23" fill="${G.cheek}" opacity="${0.6 * p.blush}"/>
      <ellipse cx="0" cy="-86" rx="80" ry="60" fill="${G.cream}"/>
      ${mouth}
      <ellipse cx="0" cy="-112" rx="25" ry="18" fill="${G.dark}"/>
      <ellipse cx="-8" cy="-118" rx="7" ry="4" fill="#fff" opacity="0.75"/>
      ${eye(-1)}${eye(1)}
      ${p.honeyCheek ? `<path d="M60,-70 q14,-8 22,6 q4,14 -10,16 q-16,0 -12,-22Z" fill="${G.honey}"/>` : ''}
    </g>
    ${p.armLFront ? arm('L') : ''}${p.armRFront ? arm('R') : ''}
  </g>`;
}
