import { compileMLIR } from '@circt/core';
import { simulate } from '@circt/sim';
import { counterBench } from './counter.mjs';

const [bits = '2', cycles = '5'] = process.argv.slice(2);
const bytecode = await compileMLIR(counterBench(Number(bits), Number(cycles)));
const { samples } = await simulate(bytecode);
for (const { name, value } of samples) console.log(`${name} = ${value}`);
