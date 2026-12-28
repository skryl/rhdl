export interface SimulationOptions {
  /** Simple no-argument MLIR function name, default main. */
  entry?: string;
  /** Time limit for each Arcilator process, in milliseconds. Default 30000. */
  timeoutMs?: number;
}
export interface SimulationResult {
  /** Matching name = hex lines in order, including repeated observations. */
  samples: Array<{ name: string; value: bigint }>;
  stdout: string;
  stderr: string;
}
/** Run trusted MLIR text or bytecode in the native Arcilator JIT. */
export declare function simulate(
  input: string | Uint8Array, options?: SimulationOptions
): Promise<SimulationResult>;
