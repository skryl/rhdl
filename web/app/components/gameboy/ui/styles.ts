import { css } from 'lit';

export const gameBoyStyles = css`
  :host {
    display: block;
    min-width: 0;
    grid-column: 1 / -1;
    container-type: inline-size;
    color: var(--text, #e0e9e0);
    font: 14px var(--mono, monospace);
    --edge: var(--line, #35534c);
    --dim: #abc0b5;
    --button: #1b302c;
    --light: var(--accent, #74e9ad);
  }

  :host([hidden]) { display: none; }
  * { box-sizing: border-box; }
  .console {
    border: 1px solid var(--edge);
    border-radius: 5px;
    background: #101d1c;
  }

  header, .row, .readout, .keys, .options, .ab {
    display: flex;
    align-items: center;
    gap: 10px;
  }

  header {
    padding: 14px 22px;
    flex-wrap: wrap;
    border-bottom: 1px solid var(--edge);
    background: #172925;
  }

  svg { color: var(--light); }
  .title { flex: 1 1 140px; min-width: 0; }
  h2 {
    margin: 0 0 3px;
    font: 600 21px/1.15 var(--ui, sans-serif);
    overflow-wrap: anywhere;
  }
  small { font-size: 13px; color: var(--dim); }
  [role=alert] { margin: 12px 20px; color: var(--warn, #f4bf66); }

  button, select {
    font: inherit;
    padding: 9px 13px;
    min-height: 38px;
    color: inherit;
    background: var(--button);
    border: 1px solid #48665c;
    border-radius: 4px;
    cursor: pointer;
    touch-action: manipulation;
  }
  button:focus-visible, select:focus-visible, canvas:focus-visible {
    outline: 2px solid var(--light);
    outline-offset: 3px;
  }
  select:disabled { opacity: .7; cursor: default; }
  button:hover, select:enabled:hover { border-color: var(--light); }
  .toggle { color: var(--light); background: #1b3a30; border-color: #407c5d; }

  .deck {
    display: grid;
    grid-template-columns: minmax(0, 1.45fr) minmax(295px, 1fr);
    gap: clamp(18px, 3.5cqw, 50px);
    align-items: center;
    max-width: 1080px;
    margin: 0 auto;
    padding: clamp(14px, 3cqw, 32px);
  }
  .display { min-width: 0; width: 100%; max-width: 540px; justify-self: center; }
  .bezel {
    padding: clamp(14px, 2.1cqw, 24px);
    border-radius: 10px 10px 34px 10px;
    border: 1px solid #465952;
    background: linear-gradient(125deg, #364843, #263934 65%, #20312f);
    box-shadow: inset 0 2px #ffffff0b, 0 4px 10px #030c0c6b;
  }
  canvas {
    display: block;
    width: 100%;
    aspect-ratio: 10 / 9;
    image-rendering: pixelated;
    /* Scale the tiny LCD on a separate layer from the console and controls. */
    transform: translateZ(0);
    background: #ddeda7;
    box-shadow: 0 0 0 3px #112421, 0 2px 0 3px #637269;
  }
  .readout {
    justify-content: space-between;
    margin-top: 15px;
    font-size: 13px;
    color: var(--dim);
    font-variant-numeric: tabular-nums;
  }
  .readout span:first-child::before {
    content: '';
    display: inline-block;
    margin: 0 7px 1px 0;
    width: 7px;
    height: 7px;
    background: var(--warn, #ffc58b);
    border-radius: 50%;
  }
  .readout span.live::before { background: var(--light); box-shadow: 0 0 7px #70ffc466; }

  .controls {
    display: grid;
    gap: clamp(22px, 3.3cqw, 40px);
    width: 100%;
    max-width: 375px;
    justify-self: center;
  }
  .launch { display: grid; gap: 10px; }
  .launch label { color: var(--dim); }
  .clock { display: flex; align-items: center; gap: 6px; font-size: 13px; cursor: pointer; }
  .clock input { accent-color: var(--light); }
  .row > button { flex: 1; }

  .joypad {
    --key: clamp(43px, 5.8cqw, 51px);
    display: grid;
    grid-template-columns: 1fr auto;
    align-items: center;
    width: 100%;
    user-select: none;
    -webkit-user-select: none;
    -webkit-touch-callout: none;
    touch-action: none;
  }
  .pad {
    padding: 0;
    color: #e4ece8;
    background: linear-gradient(#344841, #273a35);
    border: 1px solid #536b62;
    font-size: 16px;
    touch-action: none;
    box-shadow: inset 0 2px #ffffff10, 0 4px #091411;
  }
  .dpad {
    display: grid;
    grid-template: repeat(3, var(--key)) / repeat(3, var(--key));
  }
  .dpad::before {
    content: '';
    grid-area: 2 / 2;
    background: radial-gradient(circle, #192723 0 24%, #30443d 27%);
  }
  .up { grid-area: 1 / 2; border-radius: 8px 8px 0 0; border-bottom: none; box-shadow: inset 0 2px #ffffff10; }
  .down { grid-area: 3 / 2; border-radius: 0 0 8px 8px; border-top: none; }
  .left { grid-area: 2 / 1; border-radius: 8px 0 0 8px; border-right: none; }
  .right { grid-area: 2 / 3; border-radius: 0 8px 8px 0; border-left: none; }
  .ab { gap: clamp(8px, 1.8cqw, 18px); }
  .ab button {
    background: linear-gradient(145deg, #b04362, #7f2347);
    color: #fff7fb;
    border: 1px solid #cc6b86;
    width: calc(var(--key) * 1.25);
    aspect-ratio: 1;
    font-size: 23px;
    border-radius: 50%;
    box-shadow: inset 0 2px #ffffff21, 0 4px #45132b, 0 5px 0 5px #091411;
  }
  .a { margin-bottom: 38px; }
  .b { margin-top: 38px; }
  .options { grid-column: 1 / -1; margin-top: 18px; justify-content: center; gap: 14px; }
  .options button { width: 86px; border-radius: 24px; font-size: 14px; min-height: 40px; }
  .pad[aria-pressed=true], .pad:active {
    transform: translateY(3px);
    background: var(--light);
    color: #10281f;
    border-color: var(--light);
    box-shadow: 0 1px #071610;
  }
  .keys {
    justify-content: center;
    gap: 12px 17px;
    flex-wrap: wrap;
    color: var(--dim);
    font-size: 13px;
  }
  .keys span { white-space: nowrap; }
  kbd {
    display: inline-block;
    padding: 2px 5px;
    color: var(--text);
    font: inherit;
    border: 1px solid #425951;
    background: #1b2e29;
    border-radius: 4px;
  }

  @container (max-width: 665px) {
    .deck { grid-template-columns: minmax(0, 1fr); gap: 18px; }
    .display { max-width: 370px; }
    header { padding: 11px 14px; }
    .controls { gap: 18px; }
    .joypad { grid-row: 1; --key: clamp(36px, 14cqw, 48px); }
    .keys { grid-row: 2; }
    .options { margin-top: 8px; }
    .launch label { grid-column: 1 / -1; }
    .readout { margin-top: 11px; font-size: 12px; }
    .launch { grid-template-columns: 1fr 1fr; }
    .launch small { grid-column: 1 / -1; }
    .launch select, .row button { min-width: 0; padding: 6px; }
  }
  @container (max-width: 370px) {
    svg { display: none; }
    .deck { padding: 10px; }
    .launch { grid-template-columns: 1fr; }
    .keys { gap: 9px; }
    .readout { gap: 5px; }
    .joypad { --key: clamp(31px, 14cqw, 43px); }
    .dpad button { min-height: 0; }
  }
`;
