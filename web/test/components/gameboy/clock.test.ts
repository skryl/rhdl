import test from 'node:test';
import assert from 'node:assert/strict';
import { GameBoyPacer, prepareClockSlices } from '../../../app/components/gameboy/lib/clock';
import { GameBoyPad } from '../../../app/components/gameboy/lib/controls';

test('DMG pacing stays anchored to hardware dots through 600 frames without speeding up', () => {
  const pacer = new GameBoyPacer();
  const dots = 70224;
  const ms = 1000 * dots / 4194304;
  assert(pacer.take(0, dots));
  for (let frame = 1; frame <= 600; frame++) {
    const due = ms * frame;
    assert(!pacer.take(due - 0.01, dots));
    assert(pacer.take(due + 0.01, dots));
  }
  assert(pacer.take(60000, dots));
  assert(!pacer.take(60000, dots));
});

test('a short tap advances only on delivered input samples and releases after its simulated minimum', () => {
  const sent: number[] = [];
  const pad = new GameBoyPad(mask => sent.push(mask));
  pad.down('keyboard', 1);
  assert(!pad.extending);
  pad.up('keyboard', true);
  assert(pad.extending);
  pad.advance(70224, 0);
  pad.advance(70224, 0);
  pad.advance(456, 0);
  assert.deepEqual(sent, [1]);
  assert.equal(pad.predict(0xfe, [{ joystick: 0xfe, result: { cycles_run: 2 * 70224 + 456 } }]), 0xff);
  assert.equal(pad.predict(0xfe, [{ joystick: 0xfe, result: { cycles_run: 2 * 70224 } }]), 0xfe);
  const predicted = prepareClockSlices(true, 20000, 128, at =>
    pad.predict(0xfe, [{ joystick: 0xfe, result: { cycles_run: 2 * 70224 } }], at));
  assert.deepEqual(predicted.map(s => s.joystick), [0xfe, 0xff, 0xff, 0xff]);
  pad.advance(2 * 70224 + 456, 1);
  assert(!pad.extending);
  assert.deepEqual(sent, [1, 0]);
});

test('the worker clocks a scheduled LCD frame without waiting for the debugger between batches', () => {
  const samples = prepareClockSlices(true, 20000, 128, at => at < 41000 ? 254 : 255);
  assert.deepEqual(samples, [
    { dots: 20000, joystick: 254 }, { dots: 20000, joystick: 254 },
    { dots: 20000, joystick: 254 }, { dots: 10224, joystick: 255 }
  ]);
  assert.deepEqual(prepareClockSlices(false, 20000, 3200, () => 253), [{ dots: 3200, joystick: 253 }]);
  assert.deepEqual(prepareClockSlices(true, 1, 128, () => 255), [{ dots: 1, joystick: 255 }]);
});

test('a stalled browser can present on the next 60 Hz refresh without releasing a second frame immediately', () => {
  const pacer = new GameBoyPacer();
  assert(pacer.take(0, 70224));
  assert(pacer.take(120, 70224));
  assert(!pacer.take(120, 70224));
  assert(pacer.take(120 + 1000 / 60, 70224));
});

test('a two-refresh stall uses available display headroom without losing DMG phase', () => {
  const pacer = new GameBoyPacer();
  const frameMs = 1000 * 70224 / 4194304;
  let shown = 0;
  // A 60 Hz monitor has 603 refresh intervals for 600 DMG periods.
  // Two consecutive missing callbacks make a 50 ms presentation gap.
  for (let refresh = 0; refresh <= 603; refresh++) {
    if (refresh === 40 || refresh === 41) continue;
    const now = refresh * 1000 / 60;
    if (pacer.take(now, 70224)) shown++;
    assert((shown - 1) * frameMs <= now, 'The clock must never run ahead of elapsed time');
  }
  assert.equal(shown, 601, 'The first presentation starts the timer');
});

test('a late worker cannot bank missed display callbacks and then run fast', () => {
  const pacer = new GameBoyPacer();
  const frameMs = 1000 * 70224 / 4194304;
  assert(pacer.take(0, 70224));
  // First batches may take longer while the host compiles the WASM.
  for (let i = 1; i <= 3; i++) pacer.waiting(i * 1000 / 60);
  assert(pacer.take(4 * 1000 / 60, 70224));
  let shown = 0;
  for (let i = 1; i <= 600; i++) {
    if (pacer.take((i + 4) * 1000 / 60, 70224)) shown++;
  }
  assert(shown <= Math.ceil(10000 / frameMs));
});

test('scheduled clocks prefill one spare packet before the first presentation only', () => {
  const paced = new GameBoyPacer(2);
  assert(!paced.take(0, 1000, 1), 'Wait for the second scheduled packet');
  assert(paced.take(25, 1000, 2));
  assert(!paced.take(25, 70224, 1), 'Start pacing from the first visible sample');
  assert(paced.take(42, 70224, 1), 'One packet is enough after startup');
  assert(new GameBoyPacer().take(0, 1000, 1), 'Do not hold up the slower backends');
});
