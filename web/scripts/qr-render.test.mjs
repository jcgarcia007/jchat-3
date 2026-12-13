// lib/qrRender.ts: one geometry for PNG, SVG and PDF. Every style × logo × background is rasterised and READ BACK with a real decoder
// (zxing). Run from web/:  node --test scripts/qr-render.test.mjs     (QR_TABLE=1 prints the readability table)
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import test from 'node:test';
import sharp from 'sharp';
import { prepareZXingModule, readBarcodes } from 'zxing-wasm/reader';

const require = createRequire(import.meta.url);
prepareZXingModule({ overrides: { wasmBinary: readFileSync(require.resolve('zxing-wasm/reader/zxing_reader.wasm')) } });

const { QR_STYLES, QR_BACKGROUNDS, QR_LOGO_RATIO, DEFAULT_QR_OPTIONS, qrGeometry, qrSvg, qrFileName, uniqueFileNames, loadQrPrefs, saveQrPrefs } =
  await import('../lib/qrRender.ts');

const URL_TABLE = 'https://jchat.cloud/t/jchat-demo-loung-table-1a2b3c4d';
const URL_ROOM = 'https://jchat.cloud/c/jchat-demo-loung-main-9f8e7d6c';
const jchatLogo = `data:image/png;base64,${readFileSync(new URL('../public/brand/jchat-icon-192.png', import.meta.url)).toString('base64')}`;
// a worst-case venue logo: solid black square, the most confusing thing to put in the middle of a QR
const blackLogo = `data:image/png;base64,${(await sharp({ create: { width: 300, height: 120, channels: 4, background: '#000000' } }).png().toBuffer()).toString('base64')}`;
const LOGOS = { none: null, jchat: jchatLogo, venue: blackLogo };

async function raster(svg, width, over) {
  let img = sharp(Buffer.from(svg)).resize(width, width);
  if (over) img = img.flatten({ background: over });
  const { data, info } = await img.ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  return { data: new Uint8ClampedArray(data), width: info.width, height: info.height };
}

async function decode(image) {
  const [r] = await readBarcodes(image, { formats: ['QRCode'] });
  return r?.text ?? null;
}

test('every style × logo × background reads back the exact link (large and small)', async () => {
  const table = [];
  for (const style of QR_STYLES) {
    for (const [logo, logoUrl] of Object.entries(LOGOS)) {
      for (const background of QR_BACKGROUNDS) {
        for (const url of [URL_TABLE, URL_ROOM]) {
          const svg = qrSvg(url, { style, background }, logoUrl);
          const over = background === 'transparent' ? '#f2f2f2' : undefined;
          for (const px of [1024, 300]) {
            const got = await decode(await raster(svg, px, over));
            table.push({ style, logo, background, px, url: url === URL_TABLE ? 'mesa' : 'sala', ok: got === url });
          }
        }
      }
    }
  }
  if (process.env.QR_TABLE) console.table(table);
  assert.deepEqual(table.filter((r) => !r.ok), []);
});

test('transparent background: alpha 0 outside the modules, dark modules opaque; white stays opaque', async () => {
  const geo = qrGeometry(URL_TABLE, 'square', false);
  const px = geo.size * 10;
  const t = await raster(qrSvg(URL_TABLE, { style: 'square', background: 'transparent' }, null), px);
  const alpha = (img, x, y) => img.data[(y * img.width + x) * 4 + 3];
  assert.equal(alpha(t, 5, 5), 0, 'quiet zone is transparent');
  assert.equal(alpha(t, 45, 45), 255, 'first finder module is opaque');
  assert.equal(t.data[(45 * t.width + 45) * 4], 0, 'and black');
  const w = await raster(qrSvg(URL_TABLE, { style: 'square', background: 'white' }, null), px);
  assert.equal(alpha(w, 5, 5), 255);
});

test('the logo box stays inside 24 % of the width and only exists with a logo', () => {
  assert.ok(QR_LOGO_RATIO <= 0.24);
  const g = qrGeometry(URL_TABLE, 'rounded', true);
  assert.ok(g.logoBox.side / g.size <= 0.24);
  assert.ok(Math.abs(g.logoBox.x + g.logoBox.side / 2 - g.size / 2) < 0.01, 'centred');
  assert.equal(qrGeometry(URL_TABLE, 'rounded', false).logoBox, null);
  assert.ok(!qrSvg(URL_TABLE, DEFAULT_QR_OPTIONS, null).includes('<image'));
  assert.ok(qrSvg(URL_TABLE, DEFAULT_QR_OPTIONS, jchatLogo).includes('<image'));
});

test('the three styles draw differently and the size asked is the size of the SVG', () => {
  const paths = QR_STYLES.map((s) => qrGeometry(URL_TABLE, s, false).path);
  assert.equal(new Set(paths).size, 3);
  assert.match(qrSvg(URL_TABLE, DEFAULT_QR_OPTIONS, null, 2048), /width="2048" height="2048"/);
});

test('ZIP file names: {venue}-{table}.png with letters, numbers and hyphens only, no duplicates', () => {
  assert.equal(qrFileName('JChat Demo Lounge', 'Table 1'), 'jchat-demo-lounge-table-1');
  assert.equal(qrFileName('Café  Ñandú!', '../Terraza #3'), 'cafe-nandu-terraza-3');
  assert.equal(qrFileName('///', '...'), 'qr');
  assert.match(qrFileName('a'.repeat(200), 'b'.repeat(200)), /^[\p{L}\p{N}-]{1,120}$/u);
  assert.deepEqual(uniqueFileNames(['a', 'a', 'b', 'a']), ['a', 'a-2', 'b', 'a-3']);
  assert.deepEqual(uniqueFileNames(['a-2', 'a', 'a']), ['a-2', 'a', 'a-3']);
});

test('preferences are remembered per venue and survive a broken or blocked storage', () => {
  const map = new Map();
  const storage = { getItem: (k) => map.get(k) ?? null, setItem: (k, v) => map.set(k, v) };
  assert.deepEqual(loadQrPrefs(storage, 'biz1'), DEFAULT_QR_OPTIONS);
  saveQrPrefs(storage, 'biz1', { style: 'dots', background: 'transparent', logo: 'venue' });
  assert.deepEqual(loadQrPrefs(storage, 'biz1'), { style: 'dots', background: 'transparent', logo: 'venue' });
  assert.deepEqual(loadQrPrefs(storage, 'biz2'), DEFAULT_QR_OPTIONS);
  map.set([...map.keys()][0], '{"style":"hearts","background":3}');
  assert.deepEqual(loadQrPrefs(storage, 'biz1'), DEFAULT_QR_OPTIONS);
  map.set([...map.keys()][0], 'not json');
  assert.deepEqual(loadQrPrefs(storage, 'biz1'), DEFAULT_QR_OPTIONS);
  const blocked = { getItem: () => { throw new Error('SecurityError'); }, setItem: () => { throw new Error('QuotaExceeded'); } };
  assert.deepEqual(loadQrPrefs(blocked, 'biz1'), DEFAULT_QR_OPTIONS);
  assert.doesNotThrow(() => saveQrPrefs(blocked, 'biz1', DEFAULT_QR_OPTIONS));
  assert.deepEqual(loadQrPrefs(null, 'biz1'), DEFAULT_QR_OPTIONS);
});
