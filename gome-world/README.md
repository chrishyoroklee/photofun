# Gome World

Gome is a small bear with big feelings. Everything here is drawn and animated in code:
the character is one SVG function, each video is a function of time, and a script renders
the frames to an Instagram-ready MP4 (1080x1920, 30 fps, H.264, silent audio track).

## Files

- `src/gome.js` — the character. `gome(pose)` takes position, squash, head tilt, arm angles,
  eye style, mouth, hat and so on, and returns SVG.
- `src/scenes.js` — the videos: `hello`, `honey`, `sleepy`, plus the still `sheet`.
- `index.html` — live preview in a browser (`index.html?scene=honey`).
- `render.js` — renders scenes to `out/`.
- `out/` — finished videos and the character sheet.

## Render

Needs Node, Playwright with Chromium, and ffmpeg.

```sh
npm install
node render.js                      # all three videos
node render.js honey                # one video
node render.js sheet                # character sheet PNG
node render.js hello --frames 1,3   # still frames, for checking a pose
```

## Adding a video

Add `SCENES.<name> = { dur, w: 1080, h: 1920, draw(t) { ... } }` in `src/scenes.js` and return
SVG for time `t` in seconds. Keep captions between y = 250 and y = 1500 so Instagram's
buttons and caption bar do not cover them.
