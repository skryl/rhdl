import type { WasmIrSimulator } from '../../sim/runtime/wasm_ir_simulator';
import {
  initializeGameBoy, restoreGameBoyCheckpoint, setGameBoyButtons, type GameBoyCheckpoint
} from './board';
import { GameBoyPad } from './controls';

export type GameBoyStart = GameBoyCheckpoint | 'boot';

interface Assets {
  boot: Uint8Array;
  cartridge: Uint8Array;
  checkpoints: Uint8Array | null;
  ir: string;
}

async function fetchBytes(path: string, fetchImpl: typeof fetch) {
  const response = await fetchImpl(path);
  if (!response.ok) throw new Error(`Cannot load ${path} (HTTP ${response.status})`);
  return new Uint8Array(await response.arrayBuffer());
}

export async function loadGameBoyAssets(
  bootPath: string, romPath: string, checkpointPath: string | undefined,
  ir: string, fetchImpl: typeof fetch, log: (message: string) => void
): Promise<Assets> {
  const [boot, cartridge, checkpoints] = await Promise.all([
    fetchBytes(bootPath, fetchImpl),
    fetchBytes(romPath, fetchImpl),
    checkpointPath ? fetchBytes(checkpointPath, fetchImpl).catch(error => {
      log(`Game Boy cold boot requested because ${error.message}`);
      return null;
    }) : null
  ]);
  return { boot, cartridge, checkpoints, ir };
}

export function validateGameBoyCartridge(bytes: Uint8Array) {
  if (bytes.length < 0x150 || bytes.length > 2 * 1024 * 1024) {
    throw new Error('Select a Game Boy cartridge with a complete header, up to 2 MiB.');
  }
  if (bytes[0x143] === 0xc0) throw new Error('Game Boy Color-only cartridges require a color board.');
  if (bytes[0x147] > 3) throw new Error('The DMG board accepts ROM-only and MBC1 cartridges.');
  const size = bytes[0x148];
  const oddSizes: Record<number, number> = { 0x52: 72, 0x53: 80, 0x54: 96 };
  const banks = size <= 6 ? (2 << size) : oddSizes[size];
  if (!banks) throw new Error('The cartridge header must declare a ROM size up to 2 MiB.');
  if (bytes.length < banks * 16384) {
    throw new Error(`Incomplete cartridge. The header declares ${banks * 16} KiB.`);
  }
}

export class GameBoySession {
  readonly pad: GameBoyPad;
  readonly canSchedule: boolean;
  private scheduled: boolean;
  private custom: { name: string; bytes: Uint8Array } | null = null;
  start: GameBoyStart = 'boot';
  startDots = 0;
  generation = 0;
  slice = 128;
  pendingSlice?: () => void;

  constructor(
    readonly sim: WasmIrSimulator,
    private readonly assets: Assets,
    private readonly log: (message: string) => void
  ) {
    this.canSchedule = sim.runner_set_gameboy_schedule?.(true) === true;
    this.scheduled = this.canSchedule;
    this.pad = new GameBoyPad(pressed => setGameBoyButtons(sim, pressed));
    this.useDefault();
  }

  get usesSchedule() { return this.scheduled; }

  setSchedule(enabled: boolean) {
    if (!this.sim.runner_set_gameboy_schedule(enabled)) throw new Error('Game Boy clock schedule unavailable');
    this.scheduled = enabled;
  }

  get name() { return this.custom?.name ?? 'Prince of Persia'; }
  get isDefault() { return this.custom === null; }
  get canResume() { return this.isDefault && this.assets.checkpoints !== null; }
  get size() { return this.custom?.bytes.length ?? this.assets.cartridge.length; }

  insert(name: string, bytes: Uint8Array) {
    validateGameBoyCartridge(bytes);
    this.custom = { name, bytes };
    this.restart('boot');
  }

  useDefault() {
    this.custom = null;
    this.restart(this.canResume ? 'menu' : 'boot');
  }

  restart(start: GameBoyStart = this.start) {
    this.pad.clear();
    this.slice = 128;
    this.generation++;
    const { boot, cartridge, ir, checkpoints } = this.assets;
    if (this.isDefault && start !== 'boot' && checkpoints) {
      try {
        this.startDots = restoreGameBoyCheckpoint(this.sim, boot, cartridge, ir, checkpoints, start);
        this.start = start;
        this.log(`Restored ${this.name} at dot ${this.startDots} (${start})`);
        return;
      } catch (error) {
        this.assets.checkpoints = null;
        this.log(`Game Boy checkpoint rejected, falling back to cold boot. ${error}`);
      }
    }
    initializeGameBoy(this.sim, boot, this.custom?.bytes ?? cartridge);
    this.start = 'boot';
    this.startDots = 0;
    this.log(`Game Boy cold boot with ${this.name}`);
  }
}
