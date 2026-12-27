import { installSimulationWorker } from './simulation_host';
import { createMachine } from './machine';
import type { Request, Reply } from '../runtime/worker_channel';
import type { MachineCommand, MachineInit, MachineResult } from '../runtime/machine_protocol';

installSimulationWorker<MachineInit, Request<MachineCommand>, Reply<MachineResult>>((sim, init) => {
  const execute = createMachine(sim, init);
  return async ({ id, command }) => {
    const result = await execute(command);
    const transfer: Transferable[] = [];
    const snapshot = result.snapshot;
    if (snapshot) {
      transfer.push(snapshot.signals.buffer);
      for (const screen of snapshot.screens ?? []) transfer.push(screen.bytes.buffer);
      if (snapshot.uart) transfer.push(snapshot.uart.bytes.buffer);
    }
    if (result.bytes) transfer.push(result.bytes.buffer);
    return { output: { id, result }, transfer };
  };
});
