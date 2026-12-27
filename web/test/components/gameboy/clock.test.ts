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
