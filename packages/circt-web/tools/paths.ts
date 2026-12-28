import { realpathSync } from 'node:fs';
import { resolve } from 'node:path';

// Resolve the real package directory even when launched through the web/ link.
export const webRoot = resolve(realpathSync(import.meta.dir), '..');
export const workspaceRoot = resolve(process.env.CIRCT_WORKSPACE_ROOT || resolve(webRoot, '../..'));
