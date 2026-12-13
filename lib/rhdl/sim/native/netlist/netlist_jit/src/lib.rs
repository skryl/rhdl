//! Cranelift gate evaluator for the common netlist simulator.
#[path = "../../common/mod.rs"]
mod common;
use common::{Evaluator, GateDef, GateType, NetlistIR};
use cranelift::prelude::*;
use cranelift_jit::{JITBuilder, JITModule};
use cranelift_module::{Linkage, Module};
use std::mem;

/// JIT-compiled function type: fn(nets: *mut u64, lane_mask: u64) -> ()
type EvaluateFn = unsafe extern "C" fn(*mut u64, u64);

/// JIT compiler for gate-level netlists
struct NetlistJitCompiler {
    module: JITModule,
}

impl NetlistJitCompiler {
    fn new() -> Result<Self, String> {
        let mut flag_builder = settings::builder();
        flag_builder
            .set("opt_level", "speed")
            .map_err(|e| e.to_string())?;
        flag_builder
            .set("is_pic", "false")
            .map_err(|e| e.to_string())?;

        let isa_builder = cranelift_native::builder()
            .map_err(|e| format!("Failed to create ISA builder: {}", e))?;
        let isa = isa_builder
            .finish(settings::Flags::new(flag_builder))
            .map_err(|e| format!("Failed to create ISA: {}", e))?;

        let builder = JITBuilder::with_isa(isa, cranelift_module::default_libcall_names());
        let module = JITModule::new(builder);

        Ok(Self { module })
    }

    /// Compile the evaluate function for a netlist
    fn compile_evaluate(&mut self, ir: &NetlistIR) -> Result<EvaluateFn, String> {
        let mut ctx = self.module.make_context();
        let pointer_type = self.module.target_config().pointer_type();

        // Function signature: fn(nets: *mut u64, lane_mask: u64) -> ()
        let mut sig = self.module.make_signature();
        sig.params.push(AbiParam::new(pointer_type)); // nets ptr
        sig.params.push(AbiParam::new(types::I64)); // lane_mask

        ctx.func.signature = sig;

        let func_id = self
            .module
            .declare_function("evaluate", Linkage::Export, &ctx.func.signature)
            .map_err(|e| e.to_string())?;

        let mut builder_ctx = FunctionBuilderContext::new();
        let mut builder = FunctionBuilder::new(&mut ctx.func, &mut builder_ctx);

        let entry_block = builder.create_block();
        builder.append_block_params_for_function_params(entry_block);
        builder.switch_to_block(entry_block);
        builder.seal_block(entry_block);

        let nets_ptr = builder.block_params(entry_block)[0];
        let lane_mask = builder.block_params(entry_block)[1];

        // Compile each gate in schedule order
        for &gate_idx in &ir.schedule {
            let gate = &ir.gates[gate_idx];
            self.compile_gate(&mut builder, gate, nets_ptr, lane_mask);
        }

        builder.ins().return_(&[]);
        builder.finalize();

        self.module
            .define_function(func_id, &mut ctx)
            .map_err(|e| e.to_string())?;
        self.module.clear_context(&mut ctx);
        self.module
            .finalize_definitions()
            .map_err(|e| e.to_string())?;

        let code_ptr = self.module.get_finalized_function(func_id);
        Ok(unsafe { mem::transmute::<*const u8, EvaluateFn>(code_ptr) })
    }

    fn compile_gate(
        &self,
        builder: &mut FunctionBuilder,
        gate: &GateDef,
        nets_ptr: cranelift::prelude::Value,
        lane_mask: cranelift::prelude::Value,
    ) {
        let out_offset = (gate.output * 8) as i32;

        let result = match gate.gate_type {
            GateType::And => {
                let in1 = self.load_net(builder, nets_ptr, gate.inputs[0]);
                let in2 = self.load_net(builder, nets_ptr, gate.inputs[1]);
                builder.ins().band(in1, in2)
            }
            GateType::Or => {
                let in1 = self.load_net(builder, nets_ptr, gate.inputs[0]);
                let in2 = self.load_net(builder, nets_ptr, gate.inputs[1]);
                builder.ins().bor(in1, in2)
            }
            GateType::Xor => {
                let in1 = self.load_net(builder, nets_ptr, gate.inputs[0]);
                let in2 = self.load_net(builder, nets_ptr, gate.inputs[1]);
                builder.ins().bxor(in1, in2)
            }
            GateType::Not => {
                let input = self.load_net(builder, nets_ptr, gate.inputs[0]);
                let not_val = builder.ins().bnot(input);
                builder.ins().band(not_val, lane_mask)
            }
            GateType::Mux => {
                // MUX: out = (a & ~sel) | (b & sel)
                let a = self.load_net(builder, nets_ptr, gate.inputs[0]);
                let b = self.load_net(builder, nets_ptr, gate.inputs[1]);
                let sel = self.load_net(builder, nets_ptr, gate.inputs[2]);
                let not_sel = builder.ins().bnot(sel);
                let a_part = builder.ins().band(a, not_sel);
                let b_part = builder.ins().band(b, sel);
                builder.ins().bor(a_part, b_part)
            }
            GateType::Buf => self.load_net(builder, nets_ptr, gate.inputs[0]),
            GateType::Const => {
                if gate.value.unwrap_or(0) == 0 {
                    builder.ins().iconst(types::I64, 0)
                } else {
                    lane_mask
                }
            }
        };

        builder
            .ins()
            .store(MemFlags::trusted(), result, nets_ptr, out_offset);
    }

    fn load_net(
        &self,
        builder: &mut FunctionBuilder,
        nets_ptr: cranelift::prelude::Value,
        net_idx: usize,
    ) -> cranelift::prelude::Value {
        let offset = (net_idx * 8) as i32;
        builder
            .ins()
            .load(types::I64, MemFlags::trusted(), nets_ptr, offset)
    }
}

struct Backend {
    module: Option<JITModule>,
    evaluate_fn: EvaluateFn,
}

impl Evaluator for Backend {
    fn new(ir: &NetlistIR, _config: &str) -> Result<Self, String> {
        let mut compiler = NetlistJitCompiler::new()?;
        let evaluate_fn = compiler.compile_evaluate(ir)?;
        Ok(Self {
            module: Some(compiler.module),
            evaluate_fn,
        })
    }

    fn evaluate(&self, nets: &mut [u64], mask: u64) {
        // The validated gate offsets fit this simulator's net storage. Keep
        // the owning JIT module alive for the entire function lifetime.
        unsafe { (self.evaluate_fn)(nets.as_mut_ptr(), mask) }
    }
}

impl Drop for Backend {
    fn drop(&mut self) {
        if let Some(module) = self.module.take() {
            // The private generated function cannot escape its owner.
            unsafe { module.free_memory() }
        }
    }
}
