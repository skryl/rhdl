import { sha256 } from '@noble/hashes/sha2.js';
import { bytesToHex } from '@noble/hashes/utils.js';

// RHDP v1 is shared with lib/rhdl/sim/native/ir/plan.rb. The host compiler
// produces the model. Only the signal directory is needed by the explorer.
const headerSize = 76;
const maxPayload = 512 * 1024 * 1024;
const decoder = new TextDecoder('utf-8', { fatal: true });

export interface SimulatorBinding {
  path: string;
  model_id: string;
  sha256: string;
}

interface Descriptor extends SimulatorBinding {
  abi: number;
  target: string;
  profile: string;
}

const plans = new WeakMap<WebAssembly.Instance, Uint8Array>();
let local: Uint8Array | undefined;

export function bindPlan(instance: WebAssembly.Instance, plan?: Uint8Array) {
  if (plan) plans.set(instance, plan);
  else plans.delete(instance);
}

export function boundPlan(instance: WebAssembly.Instance) {
  return plans.get(instance);
}

export function verifyDigest(bytes: Uint8Array, expected: string, label: string) {
  if (bytesToHex(sha256(bytes)) !== expected) throw new Error(label + ' digest mismatch');
}

export function validatePlan(plan: Uint8Array, descriptor?: Descriptor) {
  if (plan.length < headerSize || decoder.decode(plan.subarray(0, 4)) !== 'RHDP') {
    throw new Error('Invalid saved plan header');
  }
  const view = new DataView(plan.buffer, plan.byteOffset, plan.byteLength);
  if (view.getUint32(4, true) !== 1) throw new Error('Unsupported saved plan ABI');
  const size = view.getUint32(8, true);
  if (size > maxPayload || size + headerSize !== plan.length) throw new Error('Invalid saved plan length');
  const modelId = bytesToHex(plan.subarray(12, 44));
  if (descriptor) {
    if (descriptor.abi !== 1 || descriptor.profile !== 'hw-comb-seq-1' ||
        descriptor.target !== 'wasm32-unknown-unknown') throw new Error('Unsupported model target, profile or ABI');
    if (descriptor.model_id !== modelId) throw new Error('Model identity mismatch');
    verifyDigest(plan, descriptor.sha256, 'Model');
  }
  const digest = sha256.create().update(plan.subarray(0, 44)).update(plan.subarray(headerSize)).digest();
  if (!digest.every((byte, i) => byte === plan[44 + i])) throw new Error('Invalid saved plan checksum');
  return modelId;
}

export function describeLocalPlan(plan: Uint8Array) {
  const model_id = validatePlan(plan);
  const view = new DataView(plan.buffer, plan.byteOffset, plan.byteLength);
  let offset = headerSize;
  function word() {
    if (offset + 4 > plan.length) throw new Error('Truncated signal directory');
    offset += 4;
    return view.getUint32(offset - 4, true);
  }
  function text() {
    const size = word();
    if (offset + size > plan.length) throw new Error('Invalid signal name length');
    offset += size;
    return decoder.decode(plan.subarray(offset - size, offset));
  }
  function signals(kind: 'ports' | 'nets' | 'regs') {
    const count = word();
    if (count > (plan.length - offset) / 8) throw new Error('Invalid signal count');
    const items = [];
    for (let i = 0; i < count; i++) {
      const signal = { name: text(), width: word() };
      if (kind === 'regs') text(); // startup value
      items.push(kind === 'ports' ? { ...signal, direction: word() === 1 ? 'out' : 'in' } : signal);
    }
    return items;
  }
  const metadata = JSON.stringify({
    name: text(), ports: signals('ports'), nets: signals('nets'), regs: signals('regs'),
    rhdl_model: {
      path: 'local', abi: 1, target: 'wasm32-unknown-unknown', profile: 'hw-comb-seq-1',
      model_id, sha256: bytesToHex(sha256(plan))
    }
  });
  local = plan;
  return metadata;
}

export async function readExecutionPlan(
  ir: Record<string, unknown>, binding: SimulatorBinding | undefined,
  request: (path: string) => Promise<Response>
): Promise<Uint8Array | undefined> {
  const descriptor = ir.rhdl_model as Descriptor | undefined;
  if (!descriptor) {
    if (binding) throw new Error('Missing model descriptor for this simulator');
    return undefined; // Explicit legacy input on the generic interpreter.
  }
  if (binding && descriptor.model_id !== binding.model_id) throw new Error('Simulator model identity mismatch');
  let bytes;
  if (!binding && descriptor.path === 'local') {
    if (!local) throw new Error('Reload the saved plan file');
    bytes = local;
  } else {
    if (!/^\.\/assets\/fixtures\/[\w-]+\/ir\/[\w-]+\.rhdp$/.test(descriptor.path)) {
      throw new Error('Invalid model path');
    }
    const response = await request(descriptor.path);
    if (!response.ok && response.status !== 0) throw new Error('Could not load model ' + descriptor.path);
    bytes = new Uint8Array(await response.arrayBuffer());
  }
  validatePlan(bytes, descriptor);
  return bytes;
}
