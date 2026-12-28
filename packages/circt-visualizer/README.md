# @circt/visualizer

A schematic rendering library for clients that supply layout positions and
live values. The model, hit testing and signal updates run without a browser.
Canvas 2D and WebGL 2 draw the same primitives. There are no runtime dependencies.

```sh
npm ci --ignore-scripts
npm test
```

The [web simulator](../circt-web) resolves this
library from the sibling directory `circt-visualizer`. Its main bundle
and drawing worker share the same rendering code. Use Node.js 20 or later
to develop this library independently.

The tests build ESM with TypeScript and exercise the public package in Node.
Bun and browser bundlers can use the source entry directly. A local
`npm pack` also builds the JavaScript entry for Node.

## Draw a net

Given a canvas, a client can create and draw a layout without loading a
simulation engine or a specific HDL frontend.

```js
import {
  buildRenderList, createCanvasRenderer, getThemePalette, updateRenderActivity
} from '@circt/visualizer';

const layout = buildRenderList([{
  data: { id: 'n1', nodeRole: 'net', label: 'out', liveName: 'top.out', valueKey: 'out' },
  classes: 'schem-net'
}]);
Object.assign(layout.nets[0], { x: 80, y: 40 });
const renderer = createCanvasRenderer(document.querySelector('canvas'));
const signals = new Map([['top.out', 1n]]);
updateRenderActivity({
  renderList: layout,
  signalLiveValueByName: name => signals.get(name),
  toBigInt: BigInt
});
renderer.render(layout, { x: 0, y: 0, scale: 1 }, getThemePalette());
```

For worker rendering, create a `SchematicActivity` on each side with
the same layout. After `updateRenderActivity`, send `snapshot()` to the
worker and call `apply(flags)` before redrawing. Recreate both activity
objects when the layout changes. The host owns input events, layout
calculation and worker lifecycle.
