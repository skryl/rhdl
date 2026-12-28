import type {
  GraphViewport,
  RenderList,
  ThemePalette
} from '../lib/types';
import { SchematicActivity } from '../renderers/schematic_activity';

const DEFAULT_SCHEMATIC_RENDER_WORKER_PATH = './assets/pkg/schematic_render_worker.js';

interface SchematicRenderWorkerClient {
  invalidateLayout: () => void;
  render: (renderList: RenderList, viewport: GraphViewport, palette: ThemePalette) => void;
  setCanvasSize: (pixelWidth: number, pixelHeight: number) => void;
  destroy: () => void;
}

interface CreateSchematicRenderWorkerClientOptions {
  canvas: HTMLCanvasElement | null | undefined;
  workerScriptUrl?: string;
  documentRef?: Document;
  globalRef?: typeof globalThis;
  onBackend?: (backend: string) => void;
  onFailure: () => void;
}

function resolveScriptUrl(
  scriptUrl: unknown,
  { documentRef, globalRef }: Pick<CreateSchematicRenderWorkerClientOptions, 'documentRef' | 'globalRef'> = {}
) {
  const base = documentRef?.baseURI
    || globalRef?.location?.href
    || 'http://localhost/';
  try {
    return new URL(String(scriptUrl || DEFAULT_SCHEMATIC_RENDER_WORKER_PATH), base).href;
  } catch (_err: unknown) {
    return String(scriptUrl || DEFAULT_SCHEMATIC_RENDER_WORKER_PATH);
  }
}

function toPositiveInt(value: unknown, fallback = 1): number {
  const numeric = Number(value);
  if (Number.isFinite(numeric) && numeric > 0) {
    return Math.max(1, Math.round(numeric));
  }
  return Math.max(1, Math.round(fallback || 1));
}

export function createSchematicRenderWorkerClient({
  canvas,
  workerScriptUrl = DEFAULT_SCHEMATIC_RENDER_WORKER_PATH,
  documentRef = globalThis.document,
  globalRef = globalThis,
  onBackend,
  onFailure
}: CreateSchematicRenderWorkerClientOptions): SchematicRenderWorkerClient | null {
  const WorkerCtor = globalRef?.Worker;
  if (!canvas || typeof WorkerCtor !== 'function') {
    return null;
  }
  if (typeof canvas.transferControlToOffscreen !== 'function') {
    return null;
  }

  let worker: Worker | undefined;
  let offscreen: OffscreenCanvas;
  try {
    // A browser policy may block construction. Keep the original canvas
    // available for local rendering until we know we have a worker.
    worker = new WorkerCtor(resolveScriptUrl(workerScriptUrl, { documentRef, globalRef }), { type: 'module' });
    offscreen = canvas.transferControlToOffscreen();
  } catch {
    worker?.terminate();
    return null;
  }

  function destroy() {
    if (!worker) return;
    worker.onmessage = null;
    worker.onerror = null;
    worker.onmessageerror = null;
    worker.terminate();
    worker = undefined;
  }

  function fail() {
    if (!worker) return;
    destroy();
    // Transfer is irreversible. Even a synchronous post failure needs
    // a fresh canvas after the current build or render call returns.
    queueMicrotask(onFailure);
  }

  worker.onmessage = ({ data }) => {
    if (!worker) return;
    if (data?.type === 'error') fail();
    else if (data?.type === 'ready') onBackend?.(String(data.backend || ''));
  };
  worker.onerror = event => {
    event.preventDefault();
    fail();
  };
  worker.onmessageerror = fail;

  function postMessage(message: unknown, transfer?: Transferable[]): void {
    try {
      worker?.postMessage(message, { transfer });
    } catch {
      fail();
    }
  }

  postMessage({
    type: 'init',
    canvas: offscreen,
    width: toPositiveInt(canvas.width, 800),
    height: toPositiveInt(canvas.height, 600)
  }, [offscreen]);

  let scene: SchematicActivity | undefined;
  return {
    invalidateLayout() {
      scene = undefined;
    },
    render(renderList: RenderList, viewport: GraphViewport, palette: ThemePalette): void {
      if (scene?.layout !== renderList) {
        scene = new SchematicActivity(renderList);
        postMessage({ type: 'render', renderList, viewport, palette });
        return;
      }
      postMessage({ type: 'render', activity: scene.snapshot(), viewport, palette });
    },
    setCanvasSize(pixelWidth: number, pixelHeight: number): void {
      postMessage({
        type: 'resize',
        width: toPositiveInt(pixelWidth, 1),
        height: toPositiveInt(pixelHeight, 1)
      });
    },
    destroy
  };
}
