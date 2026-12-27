import { LitElement, html, nothing } from 'lit';
import { setReadoutText } from '../../../core/lib/dom_updates';
import { readGameBoyFrame } from '../lib/board';
import { buttonForKey } from '../lib/controls';
import { paintGameBoyLcd } from '../lib/lcd';
import type { GameBoySession, GameBoyStart } from '../lib/session';
import { gameBoyStyles } from './styles';

const frameNumber = new Intl.NumberFormat('en-US');

const STARTS: Record<GameBoyStart, string> = {
  boot: 'DMG boot',
  title: 'Title',
  menu: 'New game menu',
  level1: 'Level 1'
};

const HINTS: Record<GameBoyStart, string> = {
  menu: 'Hold → at New Game to begin, or choose Level 1 to play immediately.',
  title: 'Press Enter or tap Start to advance through the story.',
  level1: 'Use ← and → to move. Hold ↓ to crouch.',
  boot: 'Cold boot runs at circuit speed and can take several minutes.'
};

export type GameBoyAction =
  | { kind: 'start'; start: GameBoyStart }
  | { kind: 'insert'; name: string; bytes: Uint8Array }
  | { kind: 'default' | 'toggle' | 'restart' };

export class GameBoyPanel extends LitElement {
  static styles = gameBoyStyles;

  private board: GameBoySession | null = null;
  private generation = -1;
  private fileRequest = 0;
  private frame = -1;
  private running = false;
  private active = false;
  private error = '';
  private redraw = false;
  private focusScreen = false;
  private image?: ImageData;
  private pixels?: Uint8Array;
  private hz = 0;
  private lastReadout = 0;

  connectedCallback() {
    super.connectedCallback();
    window.addEventListener('keydown', this.keyDown);
    window.addEventListener('keyup', this.keyUp);
    window.addEventListener('blur', this.release);
    document.addEventListener('visibilitychange', this.release);
  }

  disconnectedCallback() {
    this.fileRequest++;
    this.release();
    window.removeEventListener('keydown', this.keyDown);
    window.removeEventListener('keyup', this.keyUp);
    window.removeEventListener('blur', this.release);
    document.removeEventListener('visibilitychange', this.release);
    super.disconnectedCallback();
  }

  sync(board: GameBoySession | null, running: boolean, active: boolean, hz = 0) {
    const changed = board !== this.board;
    const generation = board?.generation ?? -1;
    const started = changed || this.generation !== generation;
    const show = !!board && active;
    const statusChanged = this.running !== running || this.active !== show;
    if (changed || (this.running && !running) || (this.active && !show)) this.release();
    if (started) {
      this.fileRequest++;
      this.generation = generation;
      this.error = '';
      this.focusScreen = show;
    }
    if (changed) {
      this.image = undefined;
      this.pixels = undefined;
    }
    this.board = board;
    this.running = running;
    this.active = show;
    this.hidden = !board;
    if (!board) {
      if (changed) this.requestUpdate();
      return;
    }
    if (!show) return;

    const frame = board.sim.runner_frame_count();
    if (started || statusChanged || frame !== this.frame || !running) {
      this.frame = frame;
      // While playing, only the canvas and its counter change at the
      // LCD clock. Re-render the controls on actual UI changes.
      if (started || statusChanged || !running || !this.paintLcd()) {
        this.redraw = true;
        this.requestUpdate();
      }
    }
    const now = performance.now();
    if (started || statusChanged || now - this.lastReadout > 500) {
      this.lastReadout = now;
      this.hz = Math.round(hz);
      this.requestUpdate();
    }
  }

  private paintLcd() {
    const screen = this.renderRoot?.querySelector('canvas');
    if (!screen || !this.board) return false;
    const ctx = screen.getContext('2d', { alpha: false });
    if (!ctx) return false;
    this.image ??= ctx.createImageData(160, 144);
    this.pixels = readGameBoyFrame(this.board.sim, this.pixels);
    paintGameBoyLcd(this.pixels, this.image.data);
    ctx.putImageData(this.image, 0, 0);
    setReadoutText(this.renderRoot.querySelector('.frame'), `Frame ${frameNumber.format(this.frame)}`);
    this.redraw = false;
    return true;
  }

  protected updated() {
    if (!this.board || !this.active) return;
    if (this.redraw) this.paintLcd();
    if (this.focusScreen) {
      this.renderRoot.querySelector('canvas')?.focus({ preventScroll: true });
      this.focusScreen = false;
    }
  }

  private send(action: GameBoyAction) {
    this.dispatchEvent(new CustomEvent('gameboy-action', { detail: action }));
    if (action.kind === 'toggle') this.renderRoot.querySelector('canvas')?.focus({ preventScroll: true });
  }

  showError(message: string) {
    this.error = message;
    this.requestUpdate();
  }

  private async openFile(event: Event) {
    const input = event.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = '';
    if (!file || !this.board) return;
    // A slow read must not retain the simulator or win over a newer choice.
    const request = ++this.fileRequest;
    const generation = this.board.generation;
    const current = () => this.fileRequest === request && this.board?.generation === generation;
    try {
      if (file.size > 2 * 1024 * 1024) throw new Error('Cartridge size exceeds 2 MiB.');
      const bytes = new Uint8Array(await file.arrayBuffer());
      if (!current()) return;
      this.send({ kind: 'insert', name: file.name, bytes });
    } catch (error) {
      if (current()) this.showError(String(error));
    }
  }

  private release = () => {
    if (!this.board) return;
    if (globalThis.document?.hidden) this.board.stopClock();
    this.board.pad.clear();
    this.requestUpdate();
  };

  private keyDown = (event: KeyboardEvent) => {
    if (!this.active || !this.board || event.defaultPrevented || event.ctrlKey ||
        event.metaKey || event.altKey || event.isComposing) return;
    const target = event.composedPath()[0];
    if (target instanceof HTMLElement) {
      if (target.isContentEditable || target.closest('input, textarea, select, [role="textbox"]')) return;
      if (target.closest('button, a') && (event.key === 'Enter' || event.key === ' ')) return;
    }
    const bit = buttonForKey(event.code);
    if (!bit) return;
    event.preventDefault();
    if (event.repeat) return;
    this.board.pad.down(event.code, bit);
    this.requestUpdate();
  };

  private keyUp = (event: KeyboardEvent) => {
    if (!this.board || !buttonForKey(event.code)) return;
    this.board.pad.up(event.code, this.running);
    this.requestUpdate();
  };

  private pointerDown(event: PointerEvent) {
    if (!this.board || event.button !== 0) return;
    event.preventDefault();
    const button = event.currentTarget as HTMLButtonElement;
    button.setPointerCapture(event.pointerId);
    this.board.pad.down(`pointer-${event.pointerId}`, Number(button.dataset.bit));
    this.requestUpdate();
  }

  private pointerUp(event: PointerEvent) {
    this.board?.pad.up(`pointer-${event.pointerId}`, this.running && event.type === 'pointerup');
    this.requestUpdate();
  }

  private control(name: string, bit: number, symbol: string, key: string) {
    const pressed = !!((this.board?.pad.held ?? 0) & bit);
    return html`<button class="pad ${name.toLowerCase()}" data-bit=${bit}
        aria-label=${name} title=${`${name} (${key})`} aria-pressed=${String(pressed)}
        @pointerdown=${this.pointerDown} @pointerup=${this.pointerUp}
        @pointercancel=${this.pointerUp} @lostpointercapture=${this.pointerUp}
        @contextmenu=${(event: Event) => event.preventDefault()}
        @click=${(event: MouseEvent) => {
          // Keyboard or assistive technology activation has no pointer events.
          if (event.detail || !this.board) return;
          this.board.pad.down('activate', bit);
          this.board.pad.up('activate', this.running);
        }}>${symbol}</button>`;
  }

  protected render() {
    const board = this.board;
    if (!board) return nothing;
    return html`
      <div class="console">
        <header>
          <svg viewBox="0 0 24 24" width="26" height="26" aria-hidden="true">
            <path d="M4 3H18V5H20V21H4Z M8 3V8H16V3 M7 21V12H17V21 M10 17V21 M14 17V21"
              fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/>
          </svg>
          <div class="title">
            <h2>${board.name}</h2>
            <small>Game Boy · ${Math.ceil(board.size / 1024)} KiB</small>
          </div>
          ${board.isDefault ? nothing : html`<button @click=${() => this.send({ kind: 'default' })}>Prince of Persia</button>`}
          <button @click=${() => this.renderRoot.querySelector<HTMLInputElement>('input[type=file]')?.click()}>Open .gb</button>
          <input type="file" accept=".gb,application/octet-stream" hidden @change=${this.openFile} />
        </header>
        ${this.error ? html`<p role="alert">${this.error}</p>` : nothing}
        <div class="deck">
          <div class="display">
            <div class="bezel">
              <canvas tabindex="0" aria-label="Game Boy LCD, 160 by 144" width="160" height="144"></canvas>
            </div>
            <div class="readout">
              <span class=${this.running ? 'live' : ''}>${this.running ? 'Running' : 'Paused'}</span>
              <span class="frame"></span>
              <span>${this.running ? (this.hz / 1000).toFixed(1) + ' kHz' : 'SM83'}</span>
            </div>
          </div>
          <section class="controls">
            <div class="launch">
              <label for="start">Start from</label>
              <select id="start" ?disabled=${!board.canResume}
                @change=${(e: Event) => this.send({ kind: 'start', start: (e.target as HTMLSelectElement).value as GameBoyStart })}>
                ${(Object.keys(STARTS) as GameBoyStart[]).map(id => html`
                  <option value=${id} ?selected=${id === board.start} ?disabled=${id !== 'boot' && !board.canResume}>${STARTS[id]}</option>`)}
              </select>
              <div class="row">
                <button class="toggle" @click=${() => this.send({ kind: 'toggle' })}>
                  ${this.running ? 'Pause' : 'Resume'}
                </button>
                <button @click=${() => this.send({ kind: 'restart' })}>Restart</button>
              </div>
              <small>${HINTS[board.start]}</small>
              ${board.canSchedule ? html`
                <label class="clock" title="Use the optimized DMG clock schedule. Uncheck to run the ordinary Verilator model.">
                  <input type="checkbox" .checked=${board.usesSchedule} @change=${(e: Event) => {
                    board.setSchedule((e.target as HTMLInputElement).checked);
                    this.renderRoot.querySelector('canvas')?.focus({ preventScroll: true });
                  }} />
                  Scheduled Verilator
                </label>` : nothing}
            </div>
            <div class="joypad" role="group" aria-label="Game Boy controls">
              <div class="dpad">
                ${this.control('Up', 4, '▲', '↑')}
                ${this.control('Left', 2, '◀', '←')}
                ${this.control('Right', 1, '▶', '→')}
                ${this.control('Down', 8, '▼', '↓')}
              </div>
              <div class="ab">
                ${this.control('B', 32, 'B', 'X or S')}
                ${this.control('A', 16, 'A', 'Z or A')}
              </div>
              <div class="options">
                ${this.control('Select', 64, 'Select', 'Shift or Backspace')}
                ${this.control('Start', 128, 'Start', 'Enter')}
              </div>
            </div>
            <div class="keys">
              <span><kbd>↑↓←→</kbd> Move</span>
              <span><kbd>Z</kbd> A</span>
              <span><kbd>X</kbd> B</span>
              <span><kbd>Shift</kbd> Select</span>
              <span><kbd>Enter</kbd> Start</span>
            </div>
          </section>
        </div>
      </div>
    `;
  }
}

customElements.define('rhdl-gameboy', GameBoyPanel);
