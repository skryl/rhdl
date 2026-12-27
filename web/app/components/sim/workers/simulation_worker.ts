import { installSimulationWorker } from './simulation_host';
import { createMachine } from './machine';
import type { Request, Reply } from '../runtime/worker_channel';
import type { MachineCommand, MachineInit, MachineResult } from '../runtime/machine_protocol';

installSimulationWorker<MachineInit, Request<MachineCommand>, Reply<MachineResult>>((sim, init) => {
  const execute = createMachine(sim, init);
  return async ({ id, command }) => {
    const result = await execute(command);
    const transfer: Transferable[] = [];
    if (result.snapshot) transfer.push(result.snapshot.signals.buffer);
    return { output: { id, result }, transfer };
  };
});
