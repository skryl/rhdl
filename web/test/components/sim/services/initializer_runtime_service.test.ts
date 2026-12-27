import test from 'node:test';
import assert from 'node:assert/strict';

import {
  resolveInitializationContext,
  resetSimulatorSession,
  seedDefaultWatchSignals,
  initializeApple2Mode
} from '../../../../app/components/sim/services/initializer_runtime_service';

test('resolveInitializationContext returns null when sim json is missing', () => {
  const context = resolveInitializationContext({
    options: {},
    dom: { irJson: { value: '' }, runnerSelect: { value: 'generic' } },
    state: { runnerPreset: 'generic' },
    getRunnerPreset: () => ({ id: 'generic' }),
    parseIrMeta: () => ({ names: [], clocks: [] }),
    log: () => {}
  });
  assert.equal(context, null);
});

test('resolveInitializationContext normalizes explorer metadata', () => {
  const parseCalls: unknown[] = [];
  const context = resolveInitializationContext({
    options: { simJson: '{"a":1}', explorerSource: '{"b":2}' },
    dom: { irJson: { value: '' }, runnerSelect: { value: 'generic' } },
    state: { runnerPreset: 'generic' },
    getRunnerPreset: () => ({ id: 'generic' }),
    parseIrMeta: (text: string) => {
      parseCalls.push(text);
      return text.includes('"a":1') ? { names: ['clk'], clocks: ['clk'] } : { names: ['x'], clocks: [] };
    },
    log: () => {}
  });
  assert.equal(context!.preset.id, 'generic');
  assert.equal(context!.explorerSource, '{"b":2}');
  assert.deepEqual(parseCalls, ['{"a":1}', '{"b":2}']);
  assert.deepEqual(context!.explorerMeta.liveSignalNames, ['clk']);
});

test('resetSimulatorSession resets runtime and apple2 state', () => {
  const calls: unknown[] = [];
  const state = {
    apple2: {
      enabled: true,
      keyQueue: [1],
      lastCpuResult: { ok: true },
      lastSpeakerToggles: 10,
      baseRomBytes: new Uint8Array([1])
    }
  };
  const runtime = {
    instance: {},
    sim: {
      destroy: () => calls.push('destroy')
    },
    irMeta: null
  };
  resetSimulatorSession({
    runtime,
    state,
    appStore: {
      dispatch: (action: { type: string }) => calls.push(action.type)
    },
    storeActions: {
      watchClear: () => ({ type: 'watchClear' }),
      breakpointClear: () => ({ type: 'breakpointClear' })
    },
    createSimulator: () => ({ created: true }),
    backend: 'compiler',
    simJson: '{}',
    simMeta: { names: [], clocks: [] },
    setCycleState: (value: unknown) => calls.push(`cycle:${value}`),
    setUiCyclesPendingState: (value: unknown) => calls.push(`pending:${value}`),
    setRunningState: (value: unknown) => calls.push(`running:${value}`),
    updateApple2SpeakerAudio: () => calls.push('speaker'),
    setMemoryDumpStatus: (value: unknown) => calls.push(`dump:${value}`),
    setMemoryResetVectorInput: (value: unknown) => calls.push(`vector:${value}`)
  });

  assert.equal((runtime.sim as { created?: boolean }).created, true);
  assert.equal(state.apple2.enabled, false);
  assert.deepEqual(state.apple2.keyQueue, []);
  assert.equal(calls.includes('watchClear'), true);
  assert.equal(calls.includes('breakpointClear'), true);
});

test('seedDefaultWatchSignals adds outputs and selected clock', () => {
  const seen: unknown[] = [];
  seedDefaultWatchSignals({
    runtime: {
      sim: {
        output_names: () => ['a', 'b', 'c', 'd', 'e']
      }
    },
    simMeta: { clocks: ['clk'] },
    addWatchSignal: (name: string) => seen.push(name),
    selectedClock: () => 'clk_user'
  });
  assert.deepEqual(seen, ['a', 'b', 'c', 'd', 'clk_user']);
});

test('initializeApple2Mode loads rom when preset enables ui', async () => {
  const logs: string[] = [];
  const state = { apple2: { enabled: false, baseRomBytes: null } };
  const loaded: unknown[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        has_signal: (name: string) => name === 'pc_debug' || name === 'speaker',
        runner_load_rom: (bytes: Uint8Array) => {
          loaded.push(bytes.length);
        }
      }
    },
    state,
    preset: { enableApple2Ui: true, romPath: '/rom.bin' },
    addWatchSignal: (name: string) => logs.push(`watch:${name}`),
    fetchImpl: async () => ({ ok: true, async arrayBuffer() { return new Uint8Array([1, 2, 3]).buffer; } }),
    log: (message: unknown) => logs.push(String(message))
  });
  assert.equal(state.apple2.enabled, true);
  assert.deepEqual(loaded, [3]);
  assert.equal(logs.some((line) => String(line).includes('Loaded runner ROM via runner_load_rom')), true);
});

test('initializeApple2Mode loads default bin into main memory and resets', async () => {
  const calls: unknown[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', bytes.length, offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/cpu/default.bin',
        offset: 0x200,
        space: 'main',
        startPc: '0x0200',
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return new Uint8Array([0xA9, 0x23]).buffer;
      }
    }),
    log: () => {}
  });

  assert.deepEqual(calls, [
    ['load', 2, 0x200, { isRom: false }],
    ['setPc', 0x0200],
    ['reset']
  ]);
});

test('initializeApple2Mode loads boot ROM default bin through runner API', async () => {
  const calls: unknown[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_load_boot_rom: (bytes: Uint8Array) => {
          calls.push(['boot', bytes.length]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/gameboy/dmg_boot.bin',
        space: 'boot_rom',
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return new Uint8Array([0x31, 0xFE, 0xFF]).buffer;
      }
    }),
    log: () => {}
  });

  assert.deepEqual(calls, [
    ['boot', 3],
    ['reset']
  ]);
});

test('initializeApple2Mode loads snapshot default bin using snapshot offset and start PC', async () => {
  const calls: unknown[] = [];
  const snapshotPayload = {
    kind: 'rhdl.apple2.ram_snapshot',
    version: 1,
    label: 'Karateka dump (PC=$B82A)',
    offset: 0x1200,
    length: 3,
    startPc: 0xB82A,
    dataB64: 'AQID'
  };

  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', Array.from(bytes), offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/mos6502/karateka_mem.rhdlsnap',
        offset: 0,
        space: 'main',
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async text() {
        return JSON.stringify(snapshotPayload);
      }
    }),
    log: () => {}
  });

  assert.deepEqual(calls, [
    ['load', [1, 2, 3], 0x1200, { isRom: false }],
    ['setPc', 0xB82A],
    ['reset']
  ]);
});

test('initializeApple2Mode bootstraps mos6502 runner after default bin reset', async () => {
  const calls: unknown[] = [];
  const logs: string[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'mos6502',
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', bytes.length, offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset']),
        has_signal: () => true,
        poke: (name: string, value: unknown) => calls.push(['poke', name, value]),
        runner_run_cycles: (cycles: number) => {
          calls.push(['run', cycles]);
          return { cycles_run: cycles };
        },
        runner_read_memory: (addr: number) => {
          if ((addr & 0xFFFF) === 0xFFFC) {
            return new Uint8Array([0x34]);
          }
          if ((addr & 0xFFFF) === 0xFFFD) {
            return new Uint8Array([0x12]);
          }
          if ((addr & 0xFFFF) === 0x1234) {
            return new Uint8Array([0xEA]);
          }
          return new Uint8Array([0x00]);
        },
        evaluate: () => calls.push(['evaluate']),
        tick: () => calls.push(['tick'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/mos6502/default.bin',
        offset: 0,
        space: 'main',
        startPc: 0x1234,
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return new Uint8Array([0x00]).buffer;
      }
    }),
    log: (message: unknown) => logs.push(String(message))
  });

  assert.deepEqual(calls, [
    ['load', 1, 0, { isRom: false }],
    ['setPc', 0x1234],
    ['reset'],
    ['poke', 'rst', 1],
    ['poke', 'rdy', 1],
    ['poke', 'irq', 1],
    ['poke', 'nmi', 1],
    ['poke', 'data_in', 0],
    ['poke', 'ext_pc_load_en', 0],
    ['poke', 'ext_a_load_en', 0],
    ['poke', 'ext_x_load_en', 0],
    ['poke', 'ext_y_load_en', 0],
    ['poke', 'ext_sp_load_en', 0],
    ['run', 1],
    ['poke', 'rst', 0],
    ['run', 5],
    ['poke', 'ext_pc_load_data', 0x1234],
    ['poke', 'ext_pc_load_en', 1],
    ['poke', 'data_in', 0xEA],
    ['poke', 'clk', 0],
    ['evaluate'],
    ['poke', 'clk', 1],
    ['tick'],
    ['poke', 'ext_pc_load_en', 0]
  ]);
  assert.equal(logs.some((line) => line.includes('MOS6502 bootstrap complete')), true);
});

test('initializeApple2Mode supports runner-mapped memory API fallback for uart runners', async () => {
  const logs: string[] = [];
  const state = { apple2: { enabled: false, baseRomBytes: null } };
  const calls: unknown[] = [];

  await initializeApple2Mode({
    runtime: {
      sim: {
        has_signal: () => false,
        runner_read_memory: (addr: number) => {
          calls.push(['read', addr]);
          return new Uint8Array([0]);
        },
        runner_write_memory: () => true,
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', bytes.length, offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state,
    preset: {
      io: {
        enabled: true,
        api: 'generic',
        memory: { addressSpace: 0xFFFFFFFF }
      },
      defaultBin: {
        path: '/fixtures/xv6_kernel.bin',
        offset: 0x80000000,
        space: 'main',
        startPc: '0x80000000',
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return new Uint8Array([1, 2, 3]).buffer;
      }
    }),
    log: (message: unknown) => logs.push(String(message))
  });

  assert.equal(state.apple2.enabled, true);
  assert.deepEqual(calls, [
    ['load', 3, 0x80000000, { isRom: false }],
    ['setPc', 0x80000000],
    ['reset']
  ]);
  assert.equal(logs.some((line) => String(line).includes('Default bin load failed')), false);
});

test('initializeApple2Mode loads riscv default disk image before default kernel bin', async () => {
  const calls: unknown[] = [];
  const logs: string[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'riscv',
        runner_riscv_load_disk: (bytes: Uint8Array, offset: number) => {
          calls.push(['disk', bytes.length, offset]);
          return true;
        },
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', bytes.length, offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultDisk: {
        path: '/fixtures/riscv/xv6_fs.img',
        offset: 0
      },
      defaultBin: {
        path: '/fixtures/riscv/xv6_kernel.bin',
        offset: 0x80000000,
        space: 'main',
        startPc: '0x80000000',
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async (path: string) => {
      if (String(path).includes('xv6_fs.img')) {
        return {
          ok: true,
          async arrayBuffer() {
            return new Uint8Array([1, 2, 3, 4]).buffer;
          }
        };
      }
      return {
        ok: true,
        async arrayBuffer() {
          return new Uint8Array([5, 6, 7]).buffer;
        }
      };
    },
    log: (message: unknown) => logs.push(String(message))
  });

  assert.deepEqual(calls, [
    ['disk', 4, 0],
    ['load', 3, 0x80000000, { isRom: false }],
    ['setPc', 0x80000000],
    ['reset']
  ]);
  assert.equal(logs.some((line) => line.includes('Loaded default disk')), true);
});

test('initializeApple2Mode loads large default disk image in chunks', async () => {
  const calls: unknown[] = [];
  const yields: unknown[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'riscv',
        runner_riscv_load_disk: (bytes: Uint8Array, offset: number) => {
          calls.push(['disk', Array.from(bytes), offset]);
          return true;
        }
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultDisk: {
        path: '/fixtures/riscv/xv6_fs.img',
        offset: 0x1000
      }
    },
    transferChunkBytes: 4,
    yieldControl: async () => {
      yields.push('yield');
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8, 9]).buffer;
      }
    }),
    log: () => {}
  });

  assert.deepEqual(calls, [
    ['disk', [1, 2, 3, 4], 0x1000],
    ['disk', [5, 6, 7, 8], 0x1004],
    ['disk', [9], 0x1008]
  ]);
  assert.equal(yields.length >= 2, true);
});

test('initializeApple2Mode loads ordered defaultAssets for riscv linux preset', async () => {
  const calls: unknown[] = [];
  const logs: string[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'riscv',
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', bytes.length, offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultAssets: [
        { kind: 'main', path: '/fixtures/riscv/linux_kernel.bin', offset: '0x80400000' },
        { kind: 'main', path: '/fixtures/riscv/linux_initramfs.cpio', offset: '0x84000000' },
        { kind: 'main', path: '/fixtures/riscv/linux_virt.dtb', offset: '0x87f00000' },
        { kind: 'main', path: '/fixtures/riscv/linux_bootstrap.bin', offset: '0x803ff000', startPc: '0x803ff000', resetAfterLoad: true }
      ]
    },
    addWatchSignal: () => {},
    fetchImpl: async (path: string) => ({
      ok: true,
      async arrayBuffer() {
        if (String(path).includes('linux_kernel')) return new Uint8Array([1, 2, 3, 4]).buffer;
        if (String(path).includes('linux_initramfs')) return new Uint8Array([5, 6, 7]).buffer;
        if (String(path).includes('virt')) return new Uint8Array([8, 9]).buffer;
        return new Uint8Array([10, 11, 12, 13, 14]).buffer;
      }
    }),
    log: (message: unknown) => logs.push(String(message))
  });

  assert.deepEqual(calls, [
    ['load', 4, 0x80400000, { isRom: false }],
    ['load', 3, 0x84000000, { isRom: false }],
    ['load', 2, 0x87f00000, { isRom: false }],
    ['load', 5, 0x803ff000, { isRom: false }],
    ['setPc', 0x803ff000],
    ['reset']
  ]);
  assert.equal(logs.some((line) => line.includes('Loaded default asset (main)')), true);
});

test('initializeApple2Mode repairs riscv start PC when reset-vector apply reports success but PC is low', async () => {
  const calls: unknown[] = [];
  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'riscv',
        has_signal: (name: string) => name === 'debug_pc' || name === 'pc_reg__pc',
        peek: (name: string) => {
          if (name === 'debug_pc') {
            return 0x00000FF0;
          }
          return 0;
        },
        poke: (name: string, value: unknown) => calls.push(['poke', name, value]),
        evaluate: () => calls.push(['evaluate']),
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', bytes.length, offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        },
        reset: () => calls.push(['reset'])
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/xv6_kernel.bin',
        offset: 0x80000000,
        space: 'main',
        startPc: '0x80000000',
        resetAfterLoad: true
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return new Uint8Array([1, 2, 3]).buffer;
      }
    }),
    log: () => {}
  });

  assert.deepEqual(calls, [
    ['load', 3, 0x80000000, { isRom: false }],
    ['setPc', 0x80000000],
    ['reset'],
    ['poke', 'pc_reg__pc', 0x80000000],
    ['poke', 'debug_pc', 0x80000000],
    ['evaluate']
  ]);
});

test('initializeApple2Mode applies riscv moderate fast-boot PHYSTOP patch to default kernel bin', async () => {
  const calls: unknown[] = [];
  const logs: string[] = [];
  const rawKernel = new Uint8Array([
    0xB7, 0x05, 0x00, 0x88, // lui a1,0x88000 (patched to 0x84000 in moderate mode)
    0x13, 0x00, 0x00, 0x00
  ]);

  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'riscv',
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', Array.from(bytes), offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        }
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/riscv/xv6_kernel.bin',
        offset: 0x80000000,
        space: 'main',
        startPc: '0x80000000',
        fastBoot: true,
        resetAfterLoad: false
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return rawKernel.buffer;
      }
    }),
    log: (message: unknown) => logs.push(String(message))
  });

  assert.deepEqual(calls, [
    ['load', [0xB7, 0x05, 0x00, 0x84, 0x13, 0x00, 0x00, 0x00], 0x80000000, { isRom: false }],
    ['setPc', 0x80000000]
  ]);
  assert.equal(logs.some((line) => line.includes('moderate fast-boot PHYSTOP patch')), true);
});

test('initializeApple2Mode applies riscv aggressive fast-boot PHYSTOP patch when requested', async () => {
  const calls: unknown[] = [];
  const logs: string[] = [];
  const rawKernel = new Uint8Array([
    0xB7, 0x05, 0x00, 0x88, // lui a1,0x88000 (patched to 0x80200 in aggressive mode)
    0x13, 0x00, 0x00, 0x00
  ]);

  await initializeApple2Mode({
    runtime: {
      sim: {
        runner_mode: () => true,
        runner_kind: () => 'riscv',
        runner_load_memory: (bytes: Uint8Array, offset: number, options: { isRom: boolean }) => {
          calls.push(['load', Array.from(bytes), offset, options]);
          return true;
        },
        runner_set_reset_vector: (pc: number) => {
          calls.push(['setPc', pc]);
          return true;
        }
      }
    },
    state: { apple2: { enabled: false, baseRomBytes: null } },
    preset: {
      defaultBin: {
        path: '/fixtures/riscv/xv6_kernel.bin',
        offset: 0x80000000,
        space: 'main',
        startPc: '0x80000000',
        fastBoot: 'aggressive',
        resetAfterLoad: false
      }
    },
    addWatchSignal: () => {},
    fetchImpl: async () => ({
      ok: true,
      async arrayBuffer() {
        return rawKernel.buffer;
      }
    }),
    log: (message: unknown) => logs.push(String(message))
  });

  assert.deepEqual(calls, [
    ['load', [0xB7, 0x05, 0x20, 0x80, 0x13, 0x00, 0x00, 0x00], 0x80000000, { isRom: false }],
    ['setPc', 0x80000000]
  ]);
  assert.equal(logs.some((line) => line.includes('aggressive fast-boot PHYSTOP patch')), true);
});

test('Game Boy initializes both ROMs with the DMG pin sequence and a cold fallback', async () => {
  const events: string[] = [];
  const sim = {
    runner_kind: () => 'gameboy',
    runner_mode: () => true,
    has_signal: () => false,
    reset: () => events.push('reset'),
    runner_load_boot_rom: (bytes: Uint8Array) => events.push('boot ' + bytes.length),
    runner_load_rom: (bytes: Uint8Array) => events.push('cart ' + bytes[0] + ' ' + bytes[0x8000]),
    poke: (pin: string, value: number) => events.push(pin + '=' + value),
    runner_run_cycles: (n: number) => {
      events.push('clock ' + n);
      return { cycles_run: n };
    },
    runner_reset_lcd: () => events.push('lcd')
  };
  const { RUNNER_PRESETS } = await import('../../../../app/components/runner/config/presets');
  const runtime = { sim, gameboy: null as Unsafe };
  const log: string[] = [];
  await initializeApple2Mode({
    runtime,
    state: { apple2: {}, backend: 'compiler' },
    preset: RUNNER_PRESETS.gameboy,
    addWatchSignal: () => {},
    fetchImpl: async (path: string) => {
      if (path.endsWith('.checkpoints')) return { ok: false, status: 404 };
      return {
        ok: true,
        arrayBuffer: async () => path.endsWith('.gb')
          ? new Uint8Array(0x8000).fill(44).buffer
          : new Uint8Array(256).buffer
      };
    },
    log: (text: string) => log.push(text)
  });
  assert.deepEqual(events, [
    'reset', 'boot 256', 'cart 44 255', 'clk_sys=0', 'is_gbc=0', 'is_sgb=0',
    'speedup=1', 'joystick=255', 'reset=1', 'clock 1', 'reset=0', 'lcd'
  ]);
  assert.equal(runtime.gameboy.name, 'Prince of Persia');
  assert.equal(runtime.gameboy.start, 'boot');
  assert.match(log.join('\n'), /cold boot/i);
  runtime.gameboy.pad.down('z', 16);
  assert.equal(events.at(-1), 'joystick=239');
  const custom = new Uint8Array(0x8000);
  custom[0] = 42;
  await runtime.gameboy.insert('custom.gb', custom);
  assert.equal(runtime.gameboy.name, 'custom.gb');
  assert.ok(events.includes('cart 42 255'));
  await assert.rejects(runtime.gameboy.insert('invalid.gb', new Uint8Array(1)), /cartridge/i);
  assert.equal(runtime.gameboy.name, 'custom.gb');
  runtime.gameboy.useDefault();
  assert.equal(runtime.gameboy.name, 'Prince of Persia');
});

test('Game Boy keeps partially loaded hardware away from Run and Step until both ROMs are ready', async () => {
  const cartridge = Promise.withResolvers<Response>();
  let destroyed = 0;
  const sim = {
    runner_kind: () => 'gameboy', runner_mode: () => true, has_signal: () => false,
    destroy() { destroyed++; }
  };
  const runtime = { sim, gameboy: null };
  const state = { apple2: { enabled: false }, backend: 'compiler' };
  const load = initializeApple2Mode({
    runtime, state, addWatchSignal() {},
    preset: {
      id: 'gameboy', defaultBin: { path: 'boot', space: 'boot_rom' },
      io: { enabled: true, api: 'gameboy', rom: { path: 'cart' } }
    },
    fetchImpl: async (path: string) => path === 'boot' ? new Response(new Uint8Array(256)) : cartridge.promise
  });
  const pending = { sim: runtime.sim, enabled: state.apple2.enabled };
  cartridge.resolve(new Response(null, { status: 404 }));
  await assert.rejects(load, /cart.*404/);
  assert.deepEqual(pending, { sim: null, enabled: false });
  assert.equal(runtime.sim, null);
  assert.equal(destroyed, 1);
});
