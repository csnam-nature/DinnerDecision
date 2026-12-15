// 쇼츠 영상 만들기: shorts.html을 1/30초씩 찍어서 MP4로 묶습니다.
//
//   node render.js                 → ../yeogiseo-shorts.mp4
//   node render.js --frames 3,11,20 → 그 시각(초)의 한 장면만 PNG로 (확인용)
//
// 필요한 것: Node.js, Playwright(Chromium), ffmpeg
const { chromium } = require('playwright');
const { execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const FPS = 30;
const here = __dirname;
const out = path.resolve(here, '..', 'yeogiseo-shorts.mp4');

(async () => {
  const args = process.argv.slice(2);
  const fi = args.indexOf('--frames');
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1080, height: 1920 }, deviceScaleFactor: 1 });
  await page.goto('file://' + path.join(here, 'shorts.html'));
  await page.evaluate(() => window.ready);

  if (fi >= 0) {
    const dir = args[fi + 2] || path.join(here, 'preview');
    fs.mkdirSync(dir, { recursive: true });
    for (const t of args[fi + 1].split(',').map(Number)) {
      await page.evaluate(t => window.setTime(t), t);
      await page.screenshot({ path: path.join(dir, `t${String(t).replace('.', '_')}.png`) });
    }
    await browser.close();
    return;
  }

  const dur = await page.evaluate(() => window.DURATION);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'shorts-'));
  const n = Math.round(dur * FPS);
  for (let i = 0; i < n; i++) {
    await page.evaluate(t => window.setTime(t), i / FPS);
    await page.screenshot({ path: path.join(dir, `f${String(i).padStart(4, '0')}.jpg`), type: 'jpeg', quality: 95 });
    if (i % 60 === 0) process.stdout.write(`\r${i}/${n}`);
  }
  await browser.close();
  console.log(`\r${n}/${n} frames`);

  // 무음 오디오 트랙을 함께 넣어 둡니다 (YouTube에서 음악을 붙이기 쉬움)
  execFileSync('ffmpeg', [
    '-y', '-loglevel', 'error',
    '-framerate', String(FPS), '-i', path.join(dir, 'f%04d.jpg'),
    '-f', 'lavfi', '-i', 'anullsrc=channel_layout=stereo:sample_rate=48000',
    '-shortest', '-c:v', 'libx264', '-preset', 'slow', '-crf', '18', '-pix_fmt', 'yuv420p',
    '-profile:v', 'high', '-movflags', '+faststart', '-c:a', 'aac', '-b:a', '128k',
    out,
  ], { stdio: 'inherit' });
  fs.rmSync(dir, { recursive: true, force: true });
  console.log('→ ' + out);
})();
