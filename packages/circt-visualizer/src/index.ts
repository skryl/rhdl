export { createAnimationState } from './animation.js';
export { createCanvasRenderer } from './canvas_renderer.js';
export { updateRenderActivity } from './render_activity.js';
export { SchematicActivity } from './schematic_activity.js';
export { applyLayoutPositions, buildRenderList } from './schematic_data_model.js';
export { buildSpatialIndex } from './spatial_index.js';
export { symbolShapes, SYMBOL_TYPES } from './symbols.js';
export {
  drawLegend, getLegendEntries, getThemePalette, resolveElementColors, resolveWireStrokeWidth
} from './themes.js';
export { createWebGLRenderer } from './webgl_renderer.js';
export type {
  ElementColorResult, GraphViewport, HighlightedSignal, RenderList, RenderNet,
  RenderPin, RenderPoint, RenderSymbol, RenderWire, SchematicElement, SpatialIndex, ThemePalette
} from './types.js';
