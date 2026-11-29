// Renders explainer.html frame by frame into an MP4 (needs Playwright + ffmpeg).
// Usage: node record.js out.mp4 [fps]   |   node record.js --stills dir t1 t2 ...
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const path = require('path');

(async () => {
  const args = process.argv.slice(2);
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1280, height: 720 } });
  await page.addInitScript(() => { window.__recording = true; });
  await page.goto('file://' + path.join(__dirname, 'explainer.html'));
  const canvas = await page.$('canvas');

  if (args[0] === '--stills') {
    const dir = args[1];
    for (const t of args.slice(2)) {
      await page.evaluate(x => window.render(x), Number(t));
      await canvas.screenshot({ path: path.join(dir, `t${t}.png`) });
    }
    await browser.close();
    return;
  }

  const out = args[0] || 'harmonic-ea-explainer.mp4';
  const fps = Number(args[1] || 24);
  const duration = await page.evaluate(() => window.DURATION);
  const ff = spawn('ffmpeg', ['-y', '-f', 'image2pipe', '-framerate', String(fps), '-i', '-',
    '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '23', '-preset', 'medium', '-movflags', '+faststart', out],
    { stdio: ['pipe', 'ignore', 'inherit'] });
  const frames = Math.round(duration * fps);
  for (let i = 0; i < frames; i++) {
    await page.evaluate(x => window.render(x), i / fps);
    const buf = await canvas.screenshot({ type: 'jpeg', quality: 92 });
    if (!ff.stdin.write(buf)) await new Promise(r => ff.stdin.once('drain', r));
  }
  ff.stdin.end();
  await new Promise(r => ff.on('close', r));
  await browser.close();
  console.log('wrote', out, frames, 'frames');
})();
