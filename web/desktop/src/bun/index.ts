import { BrowserWindow } from "electrobun/bun";

new BrowserWindow({
  title: "RHDL Simulator",
  url: "views://simulator/index.html",
  frame: {
    width: 1400,
    height: 900,
    x: 100,
    y: 100,
  },
});
