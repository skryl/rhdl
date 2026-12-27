export const counterIr = JSON.stringify({
  circt_json_version: 1, dialects: ['hw', 'comb', 'seq'],
  modules: [{
    name: 'counter',
    ports: [{ name: 'clk', direction: 'in', width: 1 }, { name: 'q', direction: 'out', width: 8 }],
    regs: [{ name: 'state', width: 8, reset_value: 0 }],
    assigns: [{ target: 'q', expr: { kind: 'signal', name: 'state', width: 8 } }],
    processes: [{ name: 'count', clocked: true, clock: 'clk', statements: [{
      kind: 'seq_assign', target: 'state',
      expr: { kind: 'binary', op: '+', width: 8,
        left: { kind: 'signal', name: 'state', width: 8 },
        right: { kind: 'literal', value: 1, width: 8 } }
    }] }],
    nets: [], instances: [], memories: [], write_ports: [], sync_read_ports: [], parameters: {}
  }]
});
