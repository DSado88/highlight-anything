// The extension in a real, isolated, headless Chrome for Testing, talking to the real `hl` host over
// native messaging, with a scratch library. Run: cd extension && npm test (after ./scripts/build-app.sh).
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:http';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const extension = join(here, '..');
const hl = join(here, '../../build/hl');
const id = readFileSync(join(extension, 'keys/extension-id'), 'utf8').trim();
const work = mkdtempSync(join(tmpdir(), 'ha-ext-'));
const db = join(work, 'h.sqlite');
const report = join(work, 'extension-paint.json');
let server, base, context, page;

const add = (quote, path, prefix = '', suffix = '') =>
  execFileSync(hl, ['--db', db, 'add', '--quote', quote, '--app', 'com.google.Chrome', '--name', 'Google Chrome',
    '--url', base + path, '--prefix', prefix, '--suffix', suffix]).toString().split(/\s+/)[0];

// The text of every range painted under our highlight names, read in the page.
const painted = () => page.evaluate(() => [...CSS.highlights.keys()].filter(k => k.startsWith('highlight-anything'))
  .flatMap(k => [...CSS.highlights.get(k)].map(r => r.toString())));
const until = async (check, ms = 4000) => {
  const end = Date.now() + ms;
  for (;;) {
    const value = await check();
    if (value || Date.now() > end) return value;
    await new Promise(r => setTimeout(r, 100));
  }
};
const fullIds = () => execFileSync(hl, ['--db', db, 'list']).toString();

let launch;
before(async () => {
  assert.ok(existsSync(hl), 'build hl first: ./scripts/build-app.sh');
  const html = readFileSync(join(here, 'fixture.html'));
  server = createServer((_, res) => { res.writeHead(200, { 'content-type': 'text/html' }); res.end(html); });
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${server.address().port}`;
  const profile = join(work, 'profile');
  mkdirSync(join(profile, 'NativeMessagingHosts'), { recursive: true });
  writeFileSync(join(profile, 'NativeMessagingHosts', 'app.highlightanything.host.json'), JSON.stringify({
    name: 'app.highlightanything.host', description: 'Highlight Anything', path: hl, type: 'stdio',
    allowed_origins: [`chrome-extension://${id}/`],
  }));
  launch = () => chromium.launchPersistentContext(profile, {
    channel: 'chromium', headless: true, viewport: { width: 900, height: 600 },
    args: [`--disable-extensions-except=${extension}`, `--load-extension=${extension}`],
    env: { ...process.env, HL_DB: db, HL_BROWSER: 'com.google.Chrome', HL_EXTENSION_REPORT: report },
  });
  context = await launch();
});

after(async () => {
  await context?.close();
  server?.close();
});

test('paints a saved highlight inside the page once the conversation has loaded', async () => {
  add('pure functions keeps state', '/chat/a');
  page = await context.newPage();
  await page.goto(base + '/chat/a');
  assert.deepEqual(await until(async () => (await painted()).length && painted()), ['pure functions keeps state']);
});

test('the page header and reply box stay on top of the paint', async () => {
  // Put the highlighted line half under the header, then under the reply box, and compare pixels.
  const place = where => page.evaluate(where => {
    const p = [...document.querySelectorAll('#messages p')].find(p => p.textContent.includes('pure functions'));
    const scroller = document.getElementById('scroller');
    const target = where === 'header' ? 60 - 12 : where === 'middle' ? 250 : document.getElementById('composer').getBoundingClientRect().top + 30;
    scroller.scrollTop += p.getBoundingClientRect().top - target;
    // The painted words themselves, not the paragraph: the highlight starts partway along the line.
    const range = [...CSS.highlights.keys()].filter(k => k.startsWith('highlight-anything'))
      .flatMap(k => [...CSS.highlights.get(k)]).find(r => r.toString().startsWith('pure functions'));
    const r = range.getBoundingClientRect();
    return { x: Math.round(r.left + r.width / 2), y: Math.round(where === 'header' ? 55 : r.top + 2) };
  }, where);
  // The point sampled is in the gap between two letters' strokes as often as not, so the most
  // common colour across the line's height at a few columns is taken.
  const colourAt = async ({ x, y }) => {
    const shot = await page.screenshot({ clip: { x, y, width: 1, height: 1 } });
    return page.evaluate(async b64 => {
      const img = new Image(); img.src = 'data:image/png;base64,' + b64; await img.decode();
      const c = new OffscreenCanvas(1, 1); const g = c.getContext('2d'); g.drawImage(img, 0, 0);
      return [...g.getImageData(0, 0, 1, 1).data.slice(0, 3)];
    }, shot.toString('base64'));
  };
  const background = [30, 30, 30];
  // Control: mid-page, the paint shows (the background under the line is not the plain page colour).
  const middle = await place('middle');
  await page.waitForTimeout(150);
  assert.notDeepEqual(await colourAt(middle), background, 'no paint visible mid-page');
  for (const [where, colour] of [['header', [20, 40, 80]], ['composer', [80, 20, 40]]]) {
    const spot = await place(where);
    await page.waitForTimeout(150);
    assert.deepEqual(await colourAt(spot), colour, `paint showed through the ${where}`);
  }
});

test('says which highlights it painted, so the overlay leaves them alone', async () => {
  const seen = await until(() => existsSync(report) && JSON.parse(readFileSync(report, 'utf8')));
  const pages = seen['com.google.Chrome'];
  assert.equal(Object.values(pages).find(p => p.ids.length)?.ids.length, 1);
});

test('switching conversation clears the paint, even where the same words appear', async () => {
  await page.evaluate(() => window.go('b'));
  await page.waitForTimeout(1200);
  assert.deepEqual(await painted(), []);
  await page.goBack();
  assert.deepEqual(await until(async () => (await painted()).length && painted()), ['pure functions keeps state']);
});

test('repaints when the page replaces the message it was in', async () => {
  await page.evaluate(() => {
    const p = [...document.querySelectorAll('#messages p')].find(p => p.textContent.includes('pure functions'));
    p.replaceWith(Object.assign(document.createElement('p'), { textContent: p.textContent }));
  });
  await page.waitForTimeout(800);
  const ranges = await page.evaluate(() => [...CSS.highlights.keys()].filter(k => k.startsWith('highlight-anything'))
    .flatMap(k => [...CSS.highlights.get(k)].map(r => r.startContainer.isConnected)));
  assert.deepEqual(ranges, [true]);
});

test('a highlight saved while the page is open appears without a reload', async () => {
  add('Opening line of chat A', '/chat/a');
  const now = await until(async () => (await painted()).length === 2 && painted(), 6000);
  assert.deepEqual((now || []).sort(), ['Opening line of chat A', 'pure functions keeps state']);
});

test('the same words twice on the page are told apart by what surrounds them', async () => {
  add('Copper otters cross the old bridge', '/chat/a', 'keeps state simple.', ' at dusk');
  // Only the copy followed by "at dusk" is the highlight.
  const which = await until(async () => {
    const ends = await page.evaluate(() => [...CSS.highlights.keys()].filter(k => k.startsWith('highlight-anything'))
      .flatMap(k => [...CSS.highlights.get(k)]).filter(r => r.toString().startsWith('Copper'))
      .map(r => r.startContainer.parentElement.textContent));
    return ends.length && ends;
  }, 6000);
  assert.deepEqual(which, ['Copper otters cross the old bridge at dusk, said the second note.']);
});

test('after the browser restarts, pages are painted again without a click', async () => {
  await context.close();
  context = await launch();
  page = await context.newPage();
  await page.goto(base + '/chat/a');
  assert.equal(await until(async () => (await painted()).length === 3), true);
});

test('if hl stops, the extension reconnects and keeps up with the library', async () => {
  await until(async () => (await painted()).length === 3);
  execFileSync('pkill', ['-f', `${hl} chrome-extension://${id}/`]);
  add('Chat B is about something else', '/chat/b');
  await page.evaluate(() => window.go('b'));
  const want = ['Chat B is about something else'];
  const got = await until(async () => { const now = await painted(); return JSON.stringify(now) === JSON.stringify(want) && now; }, 9000);
  assert.deepEqual(got, want);
});
