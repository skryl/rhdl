import { SimulationWorker, type SimulationSource } from './simulation_worker';

export interface Request<C> { id: number; command: C }
export interface Reply<R> { id: number; result: R }

interface Pending<C, R> extends Request<C> {
  resolve(result: R): void;
  reject(error: Error): void;
  transfer: Transferable[];
}

// A resident machine accepts one command at a time. A pause, a memory edit
// and a step must see the effects of preceding requests, including startup.
export class WorkerChannel<I, C, R> {
  private readonly worker: SimulationWorker<I, Request<C>, Reply<R>>;
  private readonly queue: Pending<C, R>[] = [];
  private sequence = 0;
  private closed = false;

  constructor(entry: string, source: SimulationSource, init: I,
              private readonly failed: (error: Error) => void, open?: (entry: string) => Worker) {
    this.worker = new SimulationWorker(entry, source, init,
      reply => this.receive(reply), error => this.fail(error), open);
  }

  request(command: C, transfer: Transferable[] = []): Promise<R> {
    if (this.closed) return Promise.reject(new Error('Simulation worker closed'));
    return new Promise<R>((resolve, reject) => {
      this.queue.push({ id: ++this.sequence, command, transfer, resolve, reject });
      if (this.queue.length === 1) this.send();
    });
  }

  private send() {
    const [next] = this.queue;
    if (next) this.worker.post({ id: next.id, command: next.command }, next.transfer);
  }

  private receive(reply: Reply<R>) {
    const [current] = this.queue;
    if (!current || current.id !== reply.id) {
      this.fail(new Error('Unexpected simulation worker reply sequence'));
      return;
    }
    this.queue.shift();
    current.resolve(reply.result);
    this.send();
  }

  private fail(error: Error) {
    if (this.closed) return;
    this.destroy(error);
    this.failed(error);
  }

  destroy(error = new Error('Simulation worker closed')) {
    if (this.closed) return;
    this.closed = true;
    this.worker.destroy();
    for (const pending of this.queue.splice(0)) pending.reject(error);
  }
}
