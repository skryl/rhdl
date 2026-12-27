import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import test from 'node:test';
import type { Page } from 'playwright';
import { scenes } from '../../app/components/gameboy/lib/checkpoints';
import { startBrowserTest, waitForApple2Startup } from './browser_test_harness';

async function loadGameBoy(page: Page, baseUrl: string, direct = false) {
  page.setDefaultTimeout(60000);
  const query = direct ? '?runner=gameboy' : '';
  await page.goto(`${baseUrl}/index.html${query}`, { waitUntil: 'domcontentloaded' });
  if (!direct) {
    await waitForApple2Startup(page);
    await page.selectOption('#runnerSelect', 'gameboy');
    await page.click('#loadRunnerBtn');
  }
  const panel = page.locator('rhdl-gameboy');
  await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
  assert.match(await page.innerText('#simStatus'), /RUNNING/);
  assert.equal(await page.inputValue('#backendSelect'), 'verilator');
  return panel;
}

async function readJoystick(page: Page) {
  // Step once to sample the actual pin in Runner Debug without moving focus.
  await page.evaluate(() => document.querySelector<HTMLButtonElement>('#stepBtn')!.click());
  const row = page.locator('#apple2DebugBody tr').filter({ hasText: 'joystick' });
  return Number.parseInt(await row.locator('td').last().innerText(), 16);
}

async function lcdHash(page: Page) {
  const shades = await page.locator('rhdl-gameboy canvas').evaluate(canvas => {
    if (!(canvas instanceof HTMLCanvasElement) || canvas.width !== 160 || canvas.height !== 144) {
      throw new Error('Missing Game Boy LCD');
    }
    const { data } = canvas.getContext('2d')!.getImageData(0, 0, 160, 144);
    // Map the four displayed colors back to the circuit's two-bit shades.
    const green = [237, 188, 111, 48];
    return Array.from({ length: 160 * 144 }, (_, i) => green.indexOf(data[4 * i + 1]));
  });
  assert.ok(shades.every(value => value >= 0));
  return createHash('sha256').update(Uint8Array.from(shades)).digest('hex');
}

test('Game Boy drives its active-low pins, cold boots a local cartridge and releases inputs on exit',
  { timeout: 240000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage({ hasTouch: true });
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));

    // Invalid fast-start data must still leave the hardware usable.
    await page.route('**/pop.verilator.checkpoints', route => route.fulfill({ body: 'invalid state' }));
    const panel = await loadGameBoy(page, session.baseUrl, true);
    const button = (name: string) => panel.getByRole('button', { name, exact: true });
    await button('Pause').click();
    assert.equal(await panel.locator('select').inputValue(), 'boot');
    assert.match(await page.innerText('#eventLog'), /checkpoint rejected/i);
    await page.click('#resetBtn');
    await panel.locator('canvas').focus();
    await page.keyboard.down('ArrowRight');
    await page.keyboard.down('z');
    await page.keyboard.down('Enter');
    assert.equal(await readJoystick(page), 0x6e);
    await page.keyboard.up('Enter');
    assert.equal(await readJoystick(page), 0xee);
    await page.evaluate(() => window.dispatchEvent(new Event('blur')));
    assert.equal(await readJoystick(page), 0xff);
    await page.keyboard.up('ArrowRight');
    await page.keyboard.up('z');

    await page.locator('#stepTicks').focus();
    await page.keyboard.down('x');
    assert.equal(await readJoystick(page), 0xff);
    await page.keyboard.up('x');

    const b = button('B');
    await b.hover();
    await page.mouse.down();
    assert.equal(await readJoystick(page), 0xdf);
    await page.mouse.move(1, 1);
    await page.mouse.up();
    assert.equal(await readJoystick(page), 0xff);
    await button('Resume').click();
    assert.match(await page.innerText('#simStatus'), /RUNNING/);

    const picker = panel.locator('input[type=file]');
    await picker.setInputFiles({ name: 'bad.gb', mimeType: 'application/octet-stream', buffer: Buffer.alloc(1) });
    await panel.getByRole('alert').waitFor();
    assert.equal(await panel.locator('h2').innerText(), 'Prince of Persia');
    await picker.setInputFiles({ name: 'local.gb', mimeType: 'application/octet-stream', buffer: Buffer.alloc(32768) });
    await panel.getByRole('heading', { name: 'local.gb' }).waitFor();
    assert.equal(await panel.locator('select').isDisabled(), true);
    await button('Prince of Persia').click();
    assert.equal(await panel.locator('h2').innerText(), 'Prince of Persia');
    assert.equal(await panel.getByRole('alert').count(), 0);

    await page.setViewportSize({ width: 390, height: 844 });
    await panel.scrollIntoViewIfNeeded();
    const rect = await panel.boundingBox();
    assert.ok(rect && rect.width <= 390 && rect.x >= 0 && rect.x + rect.width <= 390);
    await button('Start').tap();
    await page.selectOption('#runnerSelect', 'cpu');
    await page.click('#loadRunnerBtn');
    await panel.waitFor({ state: 'hidden' });
    await page.locator('#apple2TextScreen').waitFor({ state: 'visible' });
    assert.deepEqual(errors, []);
  });

test('Game Boy automatically runs Prince of Persia and renders each restored hardware LCD',
  { timeout: 240000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));
    const panel = await loadGameBoy(page, session.baseUrl);
    assert.equal(await panel.locator('h2').innerText(), 'Prince of Persia');
    assert.equal(await panel.locator('select').inputValue(), 'menu');
    assert.equal(await page.locator('#apple2TextScreen').isVisible(), false);

    for (const id of ['menu', 'level1', 'title'] as const) {
      if (id !== 'menu') await panel.locator('select').selectOption(id);
      await page.click('#resetBtn');
      await panel.getByRole('button', { name: 'Resume' }).waitFor();
      assert.equal(await lcdHash(page), scenes[id].lcd, id);
      const pc = page.locator('#apple2DebugBody tr').filter({ hasText: 'debug_pc' });
      assert.equal(Number.parseInt(await pc.locator('td').last().innerText(), 16), scenes[id].pc);
    }

    const scheduled = panel.getByRole('checkbox', { name: 'Scheduled Verilator' });
    assert.equal(await scheduled.count(), 1);
    assert(await scheduled.isChecked());
    await scheduled.uncheck();
    assert.equal(await lcdHash(page), scenes.title.lcd, 'changing schedule must preserve the current board');
    assert.equal(await scheduled.isChecked(), false);
    // Hold Start for one full hardware frame. The game must change its LCD
    // after the next frame, matching the independent gameplay replay.
    await page.fill('#stepTicks', String(456 * 154));
    await panel.locator('canvas').focus();
    await page.keyboard.down('Enter');
    await page.evaluate(() => document.querySelector<HTMLButtonElement>('#stepBtn')!.click());
    await panel.getByText(`Frame ${scenes.title.frame + 1}`, { exact: true }).waitFor({ timeout: 120000 });
    await page.keyboard.up('Enter');
    await scheduled.check();
    await page.click('#stepBtn');
    await panel.getByText(`Frame ${scenes.title.frame + 2}`, { exact: true }).waitFor({ timeout: 120000 });
    assert.equal(await lcdHash(page), '23236359e79a1622a96bf445e6dfee299b7fc8556b242a59700e3bba28ef0678');
    assert.deepEqual(errors, []);
  });

test('Switching Game Boy backends restores matching hardware and accepts the joypad',
  { timeout: 240000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));
    const panel = await loadGameBoy(page, session.baseUrl, true);
    for (const backend of ['arcilator', 'compiler', 'verilator']) {
      await page.selectOption('#backendSelect', backend);
      await page.locator('#loadRunnerBtn:enabled').waitFor({ state: 'attached' });
      await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
      assert.equal((await page.textContent('#backendStatus'))?.split(' (')[0].trim(), `Backend: ${backend}`);
      assert.equal(await panel.locator('select').inputValue(), 'menu');
      assert.equal(await panel.getByRole('checkbox', { name: 'Scheduled Verilator' }).count(),
        backend === 'verilator' ? 1 : 0);
      await page.click('#resetBtn');
      await panel.getByRole('button', { name: 'Resume' }).waitFor();
      assert.equal(await lcdHash(page), scenes.menu.lcd, backend);
      await panel.locator('canvas').focus();
      await page.keyboard.down('ArrowDown');
      assert.equal(await readJoystick(page), 0xf7, backend);
      await page.keyboard.up('ArrowDown');
      assert.equal(await readJoystick(page), 0xff, backend);
    }
    assert.deepEqual(errors, []);
  });
