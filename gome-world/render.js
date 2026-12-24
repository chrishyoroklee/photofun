// Renders Gome World scenes to files in out/.
//   node render.js hello honey sleepy     → out/<scene>.mp4 (1080x1920, 30 fps, H.264)
//   node render.js sheet                  → out/sheet.png
//   node render.js hello --frames 1.2,3   → out/hello_1.2.png ... (still frames for checking)
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const path = require('path');
const fs = require('fs');

const FPS = 30;
const args = process.argv.slice(2);
const fi = args.indexOf('--frames');
const stills = fi >= 0 ? args.splice(fi, 2)[1].split(',').map(Number) : null;
const names = args.length ? args : ['hello', 'honey', 'sleepy'];

(async () => {
  const out = path.join(__dirname, 'out');
  fs.mkdirSync(out, { recursive: true });
  const browser = await chromium.launch();
  for (const name of names) {
    const page = await browser.newPage();
    await page.goto('file://' + path.join(__dirname, 'index.html') + `?scene=${name}&render=1`);
    const info = await page.evaluate(() => window.sceneInfo);
    await page.setViewportSize({ width: info.w, height: info.h });
    await page.evaluate(() => document.fonts.load('700 40px Fredoka').then(() => document.fonts.ready));
    const shot = async (t) => { await page.evaluate((t) => window.setT(t), t); return page.screenshot({ type: 'png' }); };

    if (stills || !info.dur) {
      for (const t of stills || [0]) {
        const f = path.join(out, info.dur ? `${name}_${t}.png` : `${name}.png`);
        fs.writeFileSync(f, await shot(t));
        console.log('wrote', f);
      }
    } else {
      const file = path.join(out, `${name}.mp4`);
      const ff = spawn('ffmpeg', ['-y', '-loglevel', 'error', '-f', 'image2pipe', '-framerate', String(FPS), '-i', '-',
        '-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo', '-shortest',   // silent audio track; add music in the Instagram app
        '-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '96k',
        '-movflags', '+faststart', file], { stdio: ['pipe', 'inherit', 'inherit'] });
      const n = Math.round(info.dur * FPS);
      for (let i = 0; i < n; i++) {
        if (!ff.stdin.write(await shot(i / FPS))) await new Promise((r) => ff.stdin.once('drain', r));
      }
      ff.stdin.end();
      await new Promise((r) => ff.on('close', r));
      console.log('wrote', file, `(${n} frames)`);
    }
    await page.close();
  }
  await browser.close();
})();
