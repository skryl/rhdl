import { BrowserWindow, type BrowserWindowConfig } from "electrobun/bun";

const windowConfig: BrowserWindowConfig = {
  title: "RHDL Simulator",
  url: "views://simulator/index.html",
  frame: {
    width: 1400,
    height: 900,
    x: 100,
    y: 100,
  },
};

new BrowserWindow(windowConfig);
