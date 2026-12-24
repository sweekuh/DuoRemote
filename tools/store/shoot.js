// Needs Playwright.
//   node tools/store/shoot.js desktops             draws the sample desktops
//   node tools/store/shoot.js frames <captures>    puts headlines on the app captures, into docs/store
const { chromium } = require('playwright'), fs = require('fs'), path = require('path');
const root = path.resolve(__dirname, '../..');

async function desktops(browser) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  for (const v of ['export', 'dialog', 'code']) {
    await page.goto(`file://${__dirname}/desktop.html?${v}`);
    await page.screenshot({ path: `${__dirname}/desktop-${v}.jpg`, type: 'jpeg', quality: 90 });
  }
}

async function frames(browser, captures) {
  const { sizes, shots } = JSON.parse(fs.readFileSync(`${__dirname}/shots.json`));
  fs.mkdirSync(`${root}/docs/store`, { recursive: true });
  for (const shot of shots) {
    const source = ['png', 'jpg'].map(e => path.resolve(captures, `${shot.file}.${e}`)).find(fs.existsSync);
    if (!source) { console.log('no capture for', shot.file); continue; }
    for (const size of sizes[shot.file.split('-')[0]]) {
      const [width, height] = shot.landscape ? [...size].reverse() : size;
      const page = await browser.newPage({ viewport: { width, height } });
      await page.goto(`file://${__dirname}/frame.html`);
      await page.evaluate(([shot, source]) => draw(shot, 'file://' + source), [shot, source]);
      await page.screenshot({ path: `${root}/docs/store/${shot.file}-${width}x${height}.jpg`, type: 'jpeg', quality: 92 });
      await page.close();
    }
  }
}

(async () => {
  const browser = await chromium.launch();
  if (process.argv[2] === 'desktops') await desktops(browser);
  else await frames(browser, process.argv[3]);
  await browser.close();
})();
