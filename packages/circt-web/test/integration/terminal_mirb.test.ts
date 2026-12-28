import test from 'node:test';
import assert from 'node:assert/strict';
import type { Page } from 'playwright';

import { startBrowserTest } from './browser_test_harness';

type TerminalTextElement = Element & {
  dataset?: DOMStringMap;
  value?: string;
};

async function ensureTerminalOpen(page: Page): Promise<void> {
  await page.waitForSelector('#terminalPanel', { state: 'attached', timeout: 20000 });
  await page.waitForSelector('#terminalToggleBtn:enabled', { timeout: 20000 });
  const hidden = await page.$eval('#terminalPanel', (panel) => (panel as HTMLElement).hidden);
  if (hidden) {
    await page.click('#terminalToggleBtn');
  }
  await page.waitForFunction(() => {
    const panel = document.querySelector('#terminalPanel');
    return panel instanceof HTMLElement && panel.hidden === false;
  }, null, { timeout: 20000 });
}

async function readTerminalOutput(page: Page): Promise<string> {
  return page.$eval(
    '#terminalOutput',
    (el) => {
      const terminalEl = el as TerminalTextElement;
      return String(terminalEl.dataset?.terminalText ?? terminalEl.value ?? terminalEl.textContent ?? '');
    }
  );
}

async function runTerminalCommand(page: Page, command: string, expectedMarker: string, timeoutMs = 60000): Promise<void> {
  await page.click('#terminalOutput');
  await page.keyboard.type(command);
  await page.keyboard.press('Enter');
  const started = Date.now();

  while (Date.now() - started < timeoutMs) {
    const text = await readTerminalOutput(page);
    const commandPos = text.lastIndexOf(`$ ${command}`);

    if (commandPos >= 0) {
      const section = text.slice(commandPos);
      if (section.includes(expectedMarker)) {
        return;
      }
      if (section.includes('__RHDL_MIRB_ERROR__:') || section.toLowerCase().includes('error:')) {
        throw new Error(`Terminal command failed for "${command}":\n${section.slice(-600)}`);
      }
    }

    await page.waitForTimeout(200);
  }

  const tail = (await readTerminalOutput(page)).slice(-1200);
  throw new Error(`Timed out waiting for terminal marker "${expectedMarker}" after command "${command}".\nTail:\n${tail}`);
}

test('terminal mirb supports one-shot and session flows', { timeout: 300000 }, async (t) => {
  const session = await startBrowserTest(t, { assets: 'mirb' });
  if (!session) return;
  const { browser, baseUrl } = session;

  const page = await browser.newPage();
  const pageErrors: string[] = [];
  const consoleErrors: string[] = [];

  page.on('pageerror', (err) => {
    const message = String(err?.message || err);
    pageErrors.push(message);
  });
  page.on('console', (msg) => {
    if (msg.type() === 'error') {
      const text = msg.text();
      if (text.includes('Failed to load resource: the server responded with a status of 404')) {
        return;
      }
      consoleErrors.push(text);
    }
  });

  await page.goto(`${baseUrl}/index.html`, { waitUntil: 'domcontentloaded' });
  await ensureTerminalOpen(page);

  await runTerminalCommand(page, 'irb 6 * 7', '=> 42');
  await runTerminalCommand(page, 'irb "require \'rhdl\'; RHDL.minimal_runtime?"', '=> true');
  await runTerminalCommand(page, 'irb "require \'circt\'; CIRCT::Component == RHDL::Sim::Component"', '=> true');
  // Exercise the actual embedded DSL, including active-low reset inference.
  const register = `
    require 'rhdl'
    Register = Class.new(RHDL::Sim::SequentialComponent) do
      include RHDL::DSL::Sequential
      input :clk
      input :resetn
      input :mode, width: 2
      output :q, width: 8
      sequential clock: :clk, reset: :resetn, reset_values: { q: 7 } do
        q <= if_chain(width: 8).when_cond(mode < 2, 42).else_val(case_of(mode, { 2 => 19, default: 66 }))
      end
    end
    reg = Register.new
    [0, 1, 2, 3, 0].map do |m|
      reg.set_input(:mode, m)
      reg.set_input(:resetn, m == 0 ? 0 : 1)
      [0, 1].each { |v| reg.set_input(:clk, v); reg.propagate }
      reg.get_output(:q)
    end
  `.trim().split('\n').map(line => line.trim()).join('; ');
  await runTerminalCommand(page, `irb "${register}"`, '=> [7, 42, 19, 66, 7]');

  // In mruby, inherited runs after the body of Class.new. Exercise the
  // transferred ports and connections by changing a child input twice.
  const hierarchy = `
    require 'rhdl'
    class Header < RHDL::Sim::Bundle
      field :valid
    end
    Packet = Class.new(Header) { field :payload, width: 8 }
    class IOData8Bit < RHDL::Sim::Component
      input :d, width: 8
      output :y, width: 8
      behavior { y <= d ^ 15 }
    end
    class Base < RHDL::Sim::Component
      parameter :width, default: 1
      input :start
    end
    Unit = Class.new(Base) do
      parameter :width, default: 8
      input_bundle :bus, Packet, flipped: true
      input_vec :lane, count: 2
      wire :stage, width: :width
      output :out, width: :width
      instance :child, IOData8Bit
      port :bus_payload => :stage
      port :stage => [:child, :d]
      port [:child, :y] => :out
    end
    u = Unit.new.cache_combinational_behavior!(static_expressions: true)
    samples = [199, 3].map do |value|
      u.set_input(:bus_payload, value)
      u.propagate
      u.get_output(:out)
    end
    [samples, u.inputs.size, Unit._bundle_defs.size, Unit._vec_defs.size, (-3).bit_length]
  `.trim().split('\n').map(line => line.trim()).join('; ');
  await runTerminalCommand(page, `irb "${hierarchy}"`, '=> [[200, 12], 5, 1, 1, 2]');

  await runTerminalCommand(page, 'mirb', 'mirb session started');
  await runTerminalCommand(page, 'n = 10', '=> 10');
  await runTerminalCommand(page, 'n + 5', '=> 15');
  await runTerminalCommand(page, 'exit', 'mirb session closed');
  await runTerminalCommand(page, 'irb 9 - 4', '=> 5');

  const terminalOutput = await readTerminalOutput(page);
  assert.doesNotMatch(terminalOutput || '', /mirb execution timed out/);
  assert.deepEqual(pageErrors, [], `Unhandled page errors: ${pageErrors.join(' | ')}`);
  assert.deepEqual(consoleErrors, [], `Console errors: ${consoleErrors.join(' | ')}`);
});
