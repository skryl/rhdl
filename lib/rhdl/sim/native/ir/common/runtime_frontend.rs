use serde_json::{Map, Value};
use std::collections::{HashMap, HashSet};

#[derive(Clone, Debug)]
struct FrontendPort {
    name: String,
    direction: String,
    width: usize,
}

#[derive(Clone, Debug)]
struct FrontendNet {
    name: String,
    width: usize,
}

#[derive(Clone, Debug)]
struct FrontendReg {
    name: String,
    width: usize,
    reset_value: Option<Value>,
}

#[derive(Clone, Debug)]
struct FrontendAssign {
    target: String,
    expr: Value,
}

#[derive(Clone, Debug)]
struct FrontendSeqAssign {
    target: String,
    expr: Value,
}

#[derive(Clone, Debug)]
struct FrontendProcess {
    name: String,
    clock: Option<String>,
    clocked: bool,
    async_reset: Option<(String, Value)>,
    statements: Vec<FrontendSeqAssign>,
}

#[derive(Clone, Debug)]
struct FrontendMemory {
    name: String,
    depth: usize,
    width: usize,
    read_latency: usize,
    initial_data: Vec<Value>,
}

#[derive(Clone, Debug)]
struct FrontendWritePort {
    memory: String,
    clock: String,
    addr: Value,
    data: Value,
    enable: Value,
}

#[derive(Clone, Debug)]
struct FrontendSyncReadPort {
    memory: String,
    clock: String,
    addr: Value,
    data: String,
    enable: Option<Value>,
}

#[derive(Clone, Debug)]
struct FrontendInstanceConnection {
    port_name: String,
    direction: String,
    signal_name: String,
    expr: Option<Value>,
    width: usize,
}

#[derive(Clone, Debug)]
struct FrontendInstance {
    name: String,
    module_name: String,
    connections: Vec<FrontendInstanceConnection>,
}

#[derive(Clone, Debug)]
struct FrontendModule {
    name: String,
    ports: Vec<FrontendPort>,
    nets: Vec<FrontendNet>,
    regs: Vec<FrontendReg>,
    assigns: Vec<FrontendAssign>,
    processes: Vec<FrontendProcess>,
    instances: Vec<FrontendInstance>,
    memories: Vec<FrontendMemory>,
    write_ports: Vec<FrontendWritePort>,
    sync_read_ports: Vec<FrontendSyncReadPort>,
}

struct FlatState {
    ports: Vec<FrontendPort>,
    nets: Vec<FrontendNet>,
    net_names: HashSet<String>,
    regs: Vec<FrontendReg>,
    reg_names: HashSet<String>,
    assigns: Vec<FrontendAssign>,
    processes: Vec<FrontendProcess>,
    memories: Vec<FrontendMemory>,
    memory_names: HashSet<String>,
    write_ports: Vec<FrontendWritePort>,
    sync_read_ports: Vec<FrontendSyncReadPort>,
}

#[path = "runtime_arrays.rs"]
mod runtime_arrays;
#[path = "runtime_json.rs"]
mod runtime_json;
use runtime_json::{array_field, value_to_string, value_to_usize};
#[path = "runtime_model.rs"]
pub mod model;

/// Compiled bytes load the typed graph directly. The compatibility decoder
/// is only entered for a legacy text payload.
pub fn load_module(payload: &[u8]) -> Result<model::ModuleIR, String> {
    if payload.starts_with(b"RHDP") {
        return model::ModuleIR::from_plan(payload);
    }
    parse_module(std::str::from_utf8(payload).map_err(|_| "Invalid UTF-8 in legacy model")?)
}

pub fn parse_module(payload: &str) -> Result<model::ModuleIR, String> {
    let mut normalized = if payload.trim_start().starts_with('{') || payload.trim_start().starts_with('[') {
        runtime_json::normalize(payload)
            .map_err(|e| format!("Failed to parse IR JSON: {e}"))?
    } else {
        normalize_mlir_payload(payload)
            .map_err(|e| format!("Failed to parse IR MLIR: {e}"))?
    };
    lower_clocked_reads(&mut normalized)?;
    let mut module: model::ModuleIR = serde_json::from_value(normalized)
        .map_err(|e| format!("Failed to parse normalized IR payload: {e}"))?;
    module.prepare()?;
    Ok(module)
}

// Sample synchronous reads alongside ordinary registers, before memory
// writes commit. This also gives a read-only port its own clock domain.
fn lower_clocked_reads(module: &mut Value) -> Result<(), String> {
    let Some(ports) = module["sync_read_ports"].as_array_mut() else {
        return Ok(());
    };
    let ports = std::mem::take(ports);
    for port in ports {
        let memory = port["memory"].as_str().ok_or("Missing read memory")?;
        let target = port["data"].as_str().ok_or("Missing read target")?;
        let width = module["memories"].as_array().into_iter().flatten()
            .find(|mem| mem["name"] == memory)
            .and_then(|mem| mem["width"].as_u64())
            .ok_or_else(|| format!("Unknown read memory {memory}"))? as usize;
        let mut expr = memory_read_expr(memory, port["addr"].clone(), width);
        if !port["enable"].is_null() {
            expr = mux_expr(port["enable"].clone(), expr, signal_expr(target, width), width);
        }
        let process = serde_json::json!({
            "name": format!("{target}_read"), "clocked": true, "clock": port["clock"],
            "statements": [{"target": target, "expr": expr}]
        });
        module["processes"].as_array_mut().ok_or("Missing process list")?.push(process);
    }
    Ok(())
}

pub fn normalize_mlir_payload(text: &str) -> Result<Value, String> {
    let modules = extract_hw_modules(text)?;
    if modules.is_empty() {
        return Err("No hw.module definitions found".to_string());
    }

    let parsed = modules
        .iter()
        .map(|module_text| parse_mlir_module(module_text))
        .collect::<Result<Vec<_>, _>>()?;
    let top_name = select_top_module_name(&parsed)?;
    let flattened = flatten_modules(&parsed, &top_name)?;
    Ok(module_to_value(&flattened))
}

fn select_top_module_name(modules: &[FrontendModule]) -> Result<String, String> {
    if modules.is_empty() {
        return Err("No top module found in MLIR".to_string());
    }

    let instantiated = modules
        .iter()
        .flat_map(|module| module.instances.iter().map(|inst| inst.module_name.clone()))
        .collect::<HashSet<_>>();

    modules
        .iter()
        .rev()
        .find(|module| !instantiated.contains(&module.name))
        .map(|module| module.name.clone())
        .or_else(|| modules.last().map(|module| module.name.clone()))
        .ok_or_else(|| "No top module found in MLIR".to_string())
}

fn extract_hw_modules(text: &str) -> Result<Vec<String>, String> {
    let lines: Vec<&str> = text.lines().collect();
    let mut modules = Vec::new();
    let mut idx = 0usize;

    while idx < lines.len() {
        let code = code_for(lines[idx]);
        if !code.starts_with("hw.module ") {
            idx += 1;
            continue;
        }

        let start = idx;
        let mut depth = brace_delta(lines[idx]);
        idx += 1;
        while idx < lines.len() && depth > 0 {
            depth += brace_delta(lines[idx]);
            idx += 1;
        }

        if depth != 0 {
            return Err(format!("Unterminated hw.module starting at line {}", start + 1));
        }

        modules.push(lines[start..idx].join("\n"));
    }

    Ok(modules)
}

fn parse_mlir_module(module_text: &str) -> Result<FrontendModule, String> {
    let lines: Vec<&str> = module_text.lines().collect();
    let header_line = lines
        .iter()
        .map(|line| code_for(line))
        .find(|line| !line.is_empty())
        .ok_or_else(|| "Empty hw.module block".to_string())?;

    let (module_name, ports) = parse_module_header(&header_line)?;
    let output_ports: Vec<FrontendPort> = ports
        .iter()
        .filter(|port| port.direction == "out")
        .cloned()
        .collect();

    let mut module = FrontendModule {
        name: module_name.clone(),
        ports: ports.clone(),
        nets: Vec::new(),
        regs: Vec::new(),
        assigns: Vec::new(),
        processes: Vec::new(),
        instances: Vec::new(),
        memories: Vec::new(),
        write_ports: Vec::new(),
        sync_read_ports: Vec::new(),
    };

    let mut widths = ports
        .iter()
        .map(|port| (port.name.clone(), port.width))
        .collect::<HashMap<_, _>>();
    let mut clock_aliases = HashMap::<String, String>::new();
    let mut constant_values = HashMap::<String, Value>::new();
    let mut array_regs = runtime_arrays::ArrayRegisters::declare(&lines, &mut module)?;
    let mut aggregate_arrays = HashMap::<String, Vec<Value>>::new();
    let mut output_exprs = Vec::<Value>::new();

    for raw_line in lines.iter().skip(1) {
        let line = code_for(raw_line);
        if line.is_empty() || line == "}" {
            continue;
        }

        if line.starts_with("hw.output") {
            output_exprs = parse_hw_output(&line, &output_ports, &widths, &clock_aliases)?;
            continue;
        }

        if line.starts_with("seq.firmem.write_port ") {
            parse_memory_write_port(&line, &mut module, &widths, &clock_aliases)?;
            continue;
        }

        if line.starts_with("hw.instance ") {
            parse_hw_instance(
                &[],
                &line,
                &mut module,
                &mut widths,
                &clock_aliases,
            )?;
            continue;
        }

        let (lhs_raw, rhs) = line
            .split_once('=')
            .map(|(lhs, rhs)| (lhs.trim(), rhs.trim()))
            .ok_or_else(|| format!("Unsupported MLIR operation in module {}: {}", module_name, line))?;
        let lhs_values = split_top_level(lhs_raw, ',')
            .into_iter()
            .map(|entry| normalize_value_name(&entry))
            .filter(|entry| !entry.is_empty())
            .collect::<Vec<_>>();

        if rhs.starts_with("seq.to_clock ") {
            let source = normalize_value_name(rhs.trim_start_matches("seq.to_clock ").trim());
            if let Some(lhs) = lhs_values.first() {
                clock_aliases.insert(lhs.clone(), resolve_clock_name(&source, &clock_aliases));
                widths.insert(lhs.clone(), 1);
            }
            continue;
        }

        if rhs.starts_with("hw.constant ") {
            let lhs = expect_single_lhs(&lhs_values, "hw.constant")?;
            let constant_text = strip_trailing_attrs(rhs.trim_start_matches("hw.constant ").trim());
            let (value_text, width) = if let Some((value_text, ty)) = constant_text.split_once(':') {
                (value_text.trim(), parse_scalar_width(ty.trim())?)
            } else {
                let value_text = constant_text.trim();
                let width = match value_text {
                    "true" | "false" => 1,
                    _ => {
                        return Err(format!(
                            "Missing ':' separator in hw.constant and could not infer type in module {}: {}",
                            module_name, rhs
                        ))
                    }
                };
                (value_text, width)
            };
            let literal = literal_expr(value_text.trim(), width);
            widths.insert(lhs.clone(), width);
            constant_values.insert(lhs.clone(), literal_value_only(value_text.trim()));
            append_net(&mut module.nets, &lhs, width);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr: literal,
                },
            );
            continue;
        }

        if rhs.starts_with("hw.bitcast ") && rhs.contains("-> !hw.array<") {
            let lhs = expect_single_lhs(&lhs_values, "hw.bitcast")?;
            let (input, types) = split_once_required(rhs.trim_start_matches("hw.bitcast "), ':', "hw.bitcast")?;
            let name = normalize_value_name(input);
            let (_, ty) = types.split_once("->").ok_or("Missing hw.bitcast result")?;
            let (depth, width) = parse_hw_array_type(ty)?;
            if depth.checked_mul(width) != widths.get(&name).copied() {
                return Err(format!("Mismatched bitcast input width for {name}"));
            }
            let value = constant_values.get(&name)
                .ok_or_else(|| format!("Expected constant array bitcast input {name}"))?;
            let text = if value == false { "0" } else if value == true { "1" }
                else { value.as_str().ok_or("Invalid bitcast value")? };
            module.memories.push(FrontendMemory {
                name: lhs, depth, width, read_latency: 0,
                initial_data: runtime_arrays::unpack_image(text, depth, width)?,
            });
            continue;
        }

        if rhs.contains("!hw.array<") && (rhs.starts_with("hw.array_inject ")
            || rhs.starts_with("comb.mux ") || rhs.starts_with("seq.firreg ")) {
            let lhs = expect_single_lhs(&lhs_values, "array update")?;
            if array_regs.parse_update(&lhs, rhs, &mut module, &widths, &clock_aliases, &aggregate_arrays)? {
                continue;
            }
        }

        if rhs.starts_with("hw.array_create ") {
            let lhs = expect_single_lhs(&lhs_values, "hw.array_create")?;
            let (elements_text, type_text) = split_once_required(
                rhs.trim_start_matches("hw.array_create ").trim(),
                ':',
                "hw.array_create"
            )?;
            reject_aggregate_type(type_text.trim(), "hw.array_create")?;
            let element_width = parse_scalar_width(type_text.trim())?;
            let mut elements = split_top_level(elements_text, ',')
                .into_iter()
                .filter(|entry| !entry.trim().is_empty())
                .map(|entry| operand_expr(&entry, &widths, Some(element_width), &clock_aliases))
                .collect::<Result<Vec<_>, _>>()?;
            elements.reverse();
            aggregate_arrays.insert(lhs, elements);
            continue;
        }

        if rhs.starts_with("hw.aggregate_constant ") {
            let lhs = expect_single_lhs(&lhs_values, "hw.aggregate_constant")?;
            let rest = rhs.trim_start_matches("hw.aggregate_constant ").trim();
            let (elements_text, type_text) = rest.rsplit_once(':').ok_or("Missing array constant type")?;
            let array_type = parse_hw_array_type(type_text.trim())?;
            let mut elements = split_top_level(
                elements_text
                    .trim()
                    .trim_start_matches('[')
                    .trim_end_matches(']'),
                ','
            )
                .into_iter()
                .filter(|entry| !entry.trim().is_empty())
                .map(|entry| {
                    let (value_text, entry_type) = split_once_required(&entry, ':', "hw.aggregate_constant element")?;
                    reject_aggregate_type(entry_type.trim(), "hw.aggregate_constant element")?;
                    let width = parse_scalar_width(entry_type.trim())?;
                    if width != array_type.1 {
                        return Err(format!(
                            "hw.aggregate_constant element width mismatch: expected {}, got {}",
                            array_type.1,
                            width
                        ));
                    }
                    Ok(literal_expr(value_text.trim(), width))
                })
                .collect::<Result<Vec<_>, _>>()?;
            elements.reverse();
            aggregate_arrays.insert(lhs, elements);
            continue;
        }

        if rhs.starts_with("hw.array_get ") {
            let lhs = expect_single_lhs(&lhs_values, "hw.array_get")?;
            let rest = rhs.trim_start_matches("hw.array_get ").trim();
            let (target_text, type_text) = split_once_required(rest, ':', "hw.array_get")?;
            let (array_name, index_text) = parse_memory_access_target(target_text.trim())?;
            let type_parts = split_top_level(type_text, ',');
            if type_parts.len() != 2 {
                return Err(format!("Invalid hw.array_get types in module {}: {}", module_name, rhs));
            }
            let (array_len, element_width) = parse_hw_array_type(type_parts[0].trim())?;
            reject_aggregate_type(type_parts[1].trim(), "hw.array_get index")?;
            let index_width = parse_scalar_width(type_parts[1].trim())?;
            if module.memories.iter().any(|m| m.name == array_name) {
                let addr = operand_expr(&index_text, &widths, Some(index_width), &clock_aliases)?;
                append_net(&mut module.nets, &lhs, element_width);
                widths.insert(lhs.clone(), element_width);
                append_assign(&mut module.assigns, FrontendAssign {
                    target: lhs, expr: memory_read_expr(&array_name, addr, element_width),
                });
                continue;
            }
            let elements = aggregate_arrays
                .get(&array_name)
                .cloned()
                .ok_or_else(|| format!("Unknown hw.array_get source {}", array_name))?;
            if elements.len() != array_len {
                return Err(format!(
                    "hw.array_get source {} expected {} elements, got {}",
                    array_name,
                    array_len,
                    elements.len()
                ));
            }
            append_net(&mut module.nets, &lhs, element_width);
            widths.insert(lhs.clone(), element_width);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr: select_array_element_expr(
                        &elements,
                        operand_expr(&index_text, &widths, Some(index_width), &clock_aliases)?,
                        index_width,
                        element_width,
                    ),
                },
            );
            continue;
        }

        if rhs.starts_with("comb.mux ") {
            let lhs = expect_single_lhs(&lhs_values, "comb.mux")?;
            let rest = comb_operands(rhs.trim_start_matches("comb.mux "));
            let (args_text, ty_text) = split_once_required(rest, ':', "comb.mux")?;
            reject_aggregate_type(ty_text.trim(), "comb.mux")?;
            let width = parse_scalar_width(ty_text.trim())?;
            let args = split_top_level(args_text, ',');
            if args.len() != 3 {
                return Err(format!("Invalid comb.mux arity in module {}: {}", module_name, rhs));
            }
            append_net(&mut module.nets, &lhs, width);
            widths.insert(lhs.clone(), width);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr: mux_expr(
                        operand_expr(&args[0], &widths, Some(1), &clock_aliases)?,
                        operand_expr(&args[1], &widths, Some(width), &clock_aliases)?,
                        operand_expr(&args[2], &widths, Some(width), &clock_aliases)?,
                        width,
                    ),
                },
            );
            continue;
        }

        if rhs.starts_with("comb.concat ") {
            let lhs = expect_single_lhs(&lhs_values, "comb.concat")?;
            let (parts_text, types_text) = split_once_required(rhs.trim_start_matches("comb.concat ").trim(), ':', "comb.concat")?;
            let part_types = split_top_level(types_text, ',');
            let parts = split_top_level(parts_text, ',');
            if parts.len() != part_types.len() {
                return Err(format!("comb.concat argument/type mismatch in module {}: {}", module_name, rhs));
            }
            let mut exprs = Vec::new();
            let mut width = 0usize;
            for (part, ty) in parts.iter().zip(part_types.iter()) {
                reject_aggregate_type(ty.trim(), "comb.concat")?;
                let part_width = parse_scalar_width(ty.trim())?;
                width += part_width;
                exprs.push(operand_expr(part, &widths, Some(part_width), &clock_aliases)?);
            }
            append_net(&mut module.nets, &lhs, width);
            widths.insert(lhs.clone(), width);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr: concat_expr(exprs, width),
                },
            );
            continue;
        }

        if rhs.starts_with("comb.replicate ") {
            let lhs = expect_single_lhs(&lhs_values, "comb.replicate")?;
            let rest = rhs.trim_start_matches("comb.replicate ").trim();
            let (width, expr) = build_comb_replicate_expr(rest, &widths, &clock_aliases, module_name.as_str(), rhs)?;
            append_net(&mut module.nets, &lhs, width);
            widths.insert(lhs.clone(), width);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr,
                },
            );
            continue;
        }

        if rhs.starts_with("comb.extract ") {
            let lhs = expect_single_lhs(&lhs_values, "comb.extract")?;
            let rest = rhs.trim_start_matches("comb.extract ").trim();
            let (before_colon, after_colon) = split_once_required(rest, ':', "comb.extract")?;
            let (base_text, low_text) = before_colon
                .rsplit_once(" from ")
                .ok_or_else(|| format!("Invalid comb.extract syntax in module {}: {}", module_name, rhs))?;
            let (_, result_ty) = after_colon
                .split_once("->")
                .ok_or_else(|| format!("Invalid comb.extract result type in module {}: {}", module_name, rhs))?;
            reject_aggregate_type(result_ty.trim(), "comb.extract")?;
            let width = parse_scalar_width(result_ty.trim())?;
            let low = strip_trailing_attrs(low_text)
                .trim()
                .parse::<usize>()
                .map_err(|e| format!("Invalid comb.extract offset {}: {}", low_text.trim(), e))?;
            append_net(&mut module.nets, &lhs, width);
            widths.insert(lhs.clone(), width);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr: slice_expr(
                        operand_expr(base_text, &widths, None, &clock_aliases)?,
                        low,
                        width,
                    ),
                },
            );
            continue;
        }

        if rhs.starts_with("comb.icmp ") {
            let lhs = expect_single_lhs(&lhs_values, "comb.icmp")?;
            let rest = comb_operands(rhs.trim_start_matches("comb.icmp "));
            let (pred_and_args, ty_text) = split_once_required(rest, ':', "comb.icmp")?;
            reject_aggregate_type(ty_text.trim(), "comb.icmp")?;
            let operand_width = parse_scalar_width(ty_text.trim())?;
            let mut pred_split = pred_and_args.splitn(2, char::is_whitespace);
            let pred = pred_split.next().unwrap_or("").trim();
            let args_text = pred_split.next().unwrap_or("").trim();
            let args = split_top_level(args_text, ',');
            if args.len() != 2 {
                return Err(format!("Invalid comb.icmp arity in module {}: {}", module_name, rhs));
            }
            append_net(&mut module.nets, &lhs, 1);
            widths.insert(lhs.clone(), 1);
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr: binary_expr(
                        icmp_predicate_to_op(pred)?,
                        operand_expr(&args[0], &widths, Some(operand_width), &clock_aliases)?,
                        operand_expr(&args[1], &widths, Some(operand_width), &clock_aliases)?,
                        1,
                    ),
                },
            );
            continue;
        }

        if rhs.starts_with("comb.") {
            let lhs = expect_single_lhs(&lhs_values, "comb")?;
            let without_prefix = rhs.trim_start_matches("comb.");
            let mut op_split = without_prefix.splitn(2, char::is_whitespace);
            let mlir_op = op_split.next().unwrap_or("").trim();
            let rest = comb_operands(op_split.next().unwrap_or(""));
            if mlir_op == "replicate" {
                let (width, expr) = build_comb_replicate_expr(rest, &widths, &clock_aliases, module_name.as_str(), rhs)?;
                append_net(&mut module.nets, &lhs, width);
                widths.insert(lhs.clone(), width);
                append_assign(
                    &mut module.assigns,
                    FrontendAssign {
                        target: lhs,
                        expr,
                    },
                );
                continue;
            }
            let (args_text, ty_text) = split_once_required(rest, ':', mlir_op)?;
            reject_aggregate_type(ty_text.trim(), mlir_op)?;
            let width = parse_scalar_width(ty_text.trim())?;
            let args = split_top_level(args_text, ',');
            if mlir_op == "parity" && args.len() == 1 {
                let operand = operand_expr(&args[0], &widths, Some(width), &clock_aliases)?;
                append_net(&mut module.nets, &lhs, 1);
                widths.insert(lhs.clone(), 1);
                append_assign(
                    &mut module.assigns,
                    FrontendAssign {
                        target: lhs,
                        expr: unary_expr("reduce_xor", operand, 1),
                    },
                );
                continue;
            }
            if args.len() < 2 {
                return Err(format!("Invalid comb op arity for {} in module {}: {}", mlir_op, module_name, rhs));
            }
            if args.len() > 2 && !comb_op_supports_variadic_operands(mlir_op) {
                return Err(format!("Invalid comb op arity for {} in module {}: {}", mlir_op, module_name, rhs));
            }
            let runtime_op = comb_binary_op_to_runtime_op(mlir_op)?;
            append_net(&mut module.nets, &lhs, width);
            widths.insert(lhs.clone(), width);
            let mut expr = operand_expr(&args[0], &widths, None, &clock_aliases)?;
            for arg in args.iter().skip(1) {
                expr = binary_expr(
                    runtime_op,
                    expr,
                    operand_expr(arg, &widths, None, &clock_aliases)?,
                    width,
                );
            }
            append_assign(
                &mut module.assigns,
                FrontendAssign {
                    target: lhs,
                    expr,
                },
            );
            continue;
        }

        if rhs.starts_with("seq.firreg ") {
            let lhs = expect_single_lhs(&lhs_values, "seq.firreg")?;
            parse_seq_firreg(
                &lhs,
                rhs,
                &mut module,
                &mut widths,
                &clock_aliases,
                &constant_values,
            )?;
            continue;
        }

        if rhs.starts_with("seq.compreg ") {
            let lhs = expect_single_lhs(&lhs_values, "seq.compreg")?;
            parse_seq_compreg(
                &lhs,
                rhs,
                &mut module,
                &mut widths,
                &clock_aliases,
                &constant_values,
            )?;
            continue;
        }

        if rhs.starts_with("seq.firmem ") {
            let lhs = expect_single_lhs(&lhs_values, "seq.firmem")?;
            parse_memory_decl(&lhs, rhs, &mut module)?;
            continue;
        }

        if rhs.starts_with("seq.firmem.read_port ") {
            let lhs = expect_single_lhs(&lhs_values, "seq.firmem.read_port")?;
            parse_memory_read_port(&lhs, rhs, &mut module, &mut widths, &clock_aliases)?;
            continue;
        }

        if rhs.starts_with("hw.instance ") {
            parse_hw_instance(
                &lhs_values,
                rhs,
                &mut module,
                &mut widths,
                &clock_aliases,
            )?;
            continue;
        }

        if rhs.starts_with("hw.array_") || rhs.starts_with("hw.aggregate_constant ") || rhs.starts_with("hw.bitcast ") {
            return Err(format!("Unsupported MLIR operation for native runtime frontend: {}", rhs));
        }

        return Err(format!("Unsupported MLIR operation for native runtime frontend: {}", rhs));
    }

    array_regs.finish()?;
    if output_exprs.len() != output_ports.len() {
        return Err(format!(
            "hw.output arity mismatch in module {}: expected {} values, got {}",
            module_name,
            output_ports.len(),
            output_exprs.len()
        ));
    }

    for (port, expr) in output_ports.iter().zip(output_exprs.into_iter()) {
        module.assigns.push(FrontendAssign {
            target: port.name.clone(),
            expr,
        });
    }

    canonicalize_module_signal_widths(&mut module);

    Ok(module)
}

fn parse_module_header(header: &str) -> Result<(String, Vec<FrontendPort>), String> {
    let trimmed = header.trim();
    let after_prefix = trimmed
        .strip_prefix("hw.module ")
        .ok_or_else(|| format!("Invalid hw.module header: {}", trimmed))?;
    let after_name_prefix = after_prefix
        .strip_prefix('@')
        .ok_or_else(|| format!("Invalid hw.module name in header: {}", trimmed))?;
    let open_paren = after_name_prefix
        .find('(')
        .ok_or_else(|| format!("Missing port list in hw.module header: {}", trimmed))?;
    let name_and_params = after_name_prefix[..open_paren].trim();
    let module_name = name_and_params
        .split('<')
        .next()
        .unwrap_or("")
        .trim()
        .to_string();
    if module_name.is_empty() {
        return Err(format!("Missing module name in header: {}", trimmed));
    }

    let close_paren = matching_delimiter(after_name_prefix, open_paren, '(', ')')
        .ok_or_else(|| format!("Unterminated port list in hw.module header: {}", trimmed))?;
    let ports_text = &after_name_prefix[open_paren + 1..close_paren];

    let ports = split_top_level(ports_text, ',')
        .into_iter()
        .filter(|entry| !entry.trim().is_empty())
        .map(|entry| parse_port_entry(&entry))
        .collect::<Result<Vec<_>, _>>()?;

    Ok((module_name, ports))
}

fn parse_port_entry(entry: &str) -> Result<FrontendPort, String> {
    let trimmed = entry.trim();
    let (direction, rest) = trimmed
        .split_once(' ')
        .ok_or_else(|| format!("Invalid port entry: {}", trimmed))?;
    let (name_text, type_text) = split_once_required(rest.trim(), ':', "port")?;
    reject_aggregate_type(type_text.trim(), "port")?;
    Ok(FrontendPort {
        name: normalize_value_name(name_text),
        direction: direction.trim().to_string(),
        width: parse_scalar_width(type_text.trim())?,
    })
}

fn parse_hw_output(
    line: &str,
    output_ports: &[FrontendPort],
    widths: &HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
) -> Result<Vec<Value>, String> {
    let rest = line.trim_start_matches("hw.output").trim();
    if rest.is_empty() {
        return Ok(Vec::new());
    }
    let (values_text, _) = split_once_required(rest, ':', "hw.output")?;
    split_top_level(values_text, ',')
        .into_iter()
        .enumerate()
        .map(|(idx, token)| {
            let width_hint = output_ports.get(idx).map(|port| port.width).or(Some(1));
            operand_expr(&token, widths, width_hint, clock_aliases)
        })
        .collect()
}

fn parse_seq_firreg(
    lhs: &str,
    rhs: &str,
    module: &mut FrontendModule,
    widths: &mut HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
    constant_values: &HashMap<String, Value>,
) -> Result<(), String> {
    let rest = rhs.trim_start_matches("seq.firreg ").trim();
    let (before_type, type_text) = split_once_required(rest, ':', "seq.firreg")?;
    reject_aggregate_type(type_text.trim(), "seq.firreg")?;
    let width = parse_scalar_width(type_text.trim())?;
    let (operands, preset) = match before_type.split_once(" preset ") {
        Some((args, value)) => (args, Some(literal_value_only(value.trim()))),
        None => (before_type, None),
    };
    let (input_text, after_clock) = operands
        .split_once(" clock ")
        .ok_or_else(|| format!("Invalid seq.firreg syntax: {}", rhs))?;
    // Both reset modes select the reset input at a rising clock edge.
    // Keep the timing qualifier out of the clock and reset signal names.
    let mut async_reset = None;
    let (clock_text, reset_signal, reset_expr, reset_value) =
        if let Some((clock_part, reset_part)) = after_clock.split_once(" reset ") {
            let (timing, operands) = split_once_required(reset_part, ' ', "seq.firreg reset timing")?;
            let (signal, value) = split_once_required(operands, ',', "seq.firreg reset")?;
            let constant = constant_values.get(&normalize_value_name(value.trim())).cloned();
            match timing {
                "sync" => {}
                "async" => {
                    let clear = constant.clone().ok_or_else(|| {
                        format!("seq.firreg {lhs}: an asynchronous reset requires a constant reset value")
                    })?;
                    async_reset = Some((normalize_value_name(signal.trim()), clear));
                }
                _ => return Err(format!("Invalid seq.firreg reset timing: {rhs}")),
            }
            (
                clock_part.trim(),
                Some(signal.trim()),
                Some(operand_expr(value, widths, Some(width), clock_aliases)?),
                constant,
            )
        } else {
            (after_clock.trim(), None, None, None)
        };

    widths.insert(lhs.to_string(), width);
    // A preset applies only on construction and on full simulator resets.
    append_reg(&mut module.regs, lhs, width, preset.or(reset_value));
    let input_expr = operand_expr(input_text, widths, Some(width), clock_aliases)?;
    let seq_expr = if let (Some(reset_signal), Some(reset_expr)) = (reset_signal.as_ref(), reset_expr) {
        mux_expr(
            operand_expr(reset_signal, widths, Some(1), clock_aliases)?,
            reset_expr,
            input_expr,
            width,
        )
    } else {
        input_expr
    };
    module.processes.push(FrontendProcess {
        name: format!("seq__{}", lhs),
        clock: Some(resolve_clock_name(&normalize_value_name(clock_text), clock_aliases)),
        clocked: true,
        async_reset,
        statements: vec![FrontendSeqAssign {
            target: lhs.to_string(),
            expr: seq_expr,
        }],
    });
    Ok(())
}

fn parse_seq_compreg(
    lhs: &str,
    rhs: &str,
    module: &mut FrontendModule,
    widths: &mut HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
    constant_values: &HashMap<String, Value>,
) -> Result<(), String> {
    let rest = rhs.trim_start_matches("seq.compreg ").trim();
    let (before_type, type_text) = split_once_required(rest, ':', "seq.compreg")?;
    reject_aggregate_type(type_text.trim(), "seq.compreg")?;
    let width = parse_scalar_width(type_text.trim())?;

    let (data_text, after_data) = split_once_required(before_type, ',', "seq.compreg")?;
    let (clock_text, reset_signal, reset_expr, reset_value) = if let Some((clock_part, reset_part)) = after_data.trim().split_once(" reset ") {
        let (signal_text, value_text) = split_once_required(reset_part, ',', "seq.compreg reset")?;
        let reset_name = normalize_value_name(value_text.trim());
        (
            clock_part.trim(),
            Some(signal_text.trim().to_string()),
            Some(operand_expr(value_text, widths, Some(width), clock_aliases)?),
            constant_values.get(&reset_name).cloned(),
        )
    } else {
        (after_data.trim(), None, None, None)
    };

    widths.insert(lhs.to_string(), width);
    append_reg(&mut module.regs, lhs, width, reset_value.clone());
    let data_expr = operand_expr(data_text, widths, Some(width), clock_aliases)?;
    let seq_expr = if let (Some(reset_signal), Some(reset_expr)) = (reset_signal.as_ref(), reset_expr) {
        mux_expr(
            operand_expr(reset_signal, widths, Some(1), clock_aliases)?,
            reset_expr,
            data_expr,
            width,
        )
    } else {
        data_expr
    };
    module.processes.push(FrontendProcess {
        name: format!("seq__{}", lhs),
        clock: Some(resolve_clock_name(&normalize_value_name(clock_text), clock_aliases)),
        clocked: true,
        async_reset: None,
        statements: vec![FrontendSeqAssign {
            target: lhs.to_string(),
            expr: seq_expr,
        }],
    });
    Ok(())
}

fn parse_memory_decl(lhs: &str, rhs: &str, module: &mut FrontendModule) -> Result<(), String> {
    let rest = rhs.trim_start_matches("seq.firmem ").trim();
    // A display name can be shared by multiple banks. Retain the SSA name
    // from the left-hand side as the identity used by all memory ports.
    let rest = match rest.strip_prefix("name ") {
        Some(named) => parse_quoted_string(named)?.1.trim_start(),
        None => rest,
    };
    let (params, type_text) = split_once_required(rest, ':', "seq.firmem")?;
    // As in the typed importer, accept only representable memory timings.
    let settings: Vec<_> = params.split(',').map(str::trim).collect();
    let read_latency = match settings.as_slice() {
        [latency @ ("0" | "1"), "1", "old" | "undefined", "port_order" | "undefined"] => {
            usize::from(*latency == "1")
        }
        _ => return Err(format!("Unsupported seq.firmem settings: {params}")),
    };
    let (depth, width) = parse_firmem_type(type_text.trim())?;
    module.memories.push(FrontendMemory {
        name: lhs.to_string(),
        depth,
        width,
        read_latency,
        initial_data: Vec::new(),
    });
    Ok(())
}

fn memory_port_controls(
    text: &str,
    widths: &HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
) -> Result<(String, Option<Value>), String> {
    let (clock, enable) = match text.split_once(" enable ") {
        Some((clock, en)) => (
            clock,
            Some(operand_expr(en.trim(), widths, Some(1), clock_aliases)?),
        ),
        None => (text, None),
    };
    let name = resolve_clock_name(&normalize_value_name(clock.trim()), clock_aliases);
    Ok((name, enable))
}

fn parse_memory_write_port(
    line: &str,
    module: &mut FrontendModule,
    widths: &HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
) -> Result<(), String> {
    let rest = line.trim_start_matches("seq.firmem.write_port ").trim();
    let (before_type, _) = split_once_required(rest, ':', "seq.firmem.write_port")?;
    if before_type.split_whitespace().any(|part| part == "mask") {
        return Err("Unsupported seq.firmem.write_port mask operand".into());
    }
    let (target_text, rhs_text) = split_once_required(before_type, '=', "seq.firmem.write_port")?;
    let (memory_name, addr_text) = parse_memory_access_target(target_text.trim())?;
    let (data_text, clock_and_enable) = rhs_text
        .split_once(", clock ")
        .ok_or_else(|| format!("Invalid seq.firmem.write_port syntax: {}", line))?;
    let (clock, enable) = memory_port_controls(clock_and_enable, widths, clock_aliases)?;

    let memory = module
        .memories
        .iter()
        .find(|memory| memory.name == memory_name)
        .ok_or_else(|| format!("Unknown memory {} referenced by write port", memory_name))?;

    module.write_ports.push(FrontendWritePort {
        memory: memory_name,
        clock,
        addr: operand_expr(
            &addr_text,
            widths,
            Some(memory_addr_width(memory.depth)),
            clock_aliases,
        )?,
        data: operand_expr(data_text, widths, Some(memory.width), clock_aliases)?,
        enable: enable.unwrap_or_else(|| literal_expr("1", 1)),
    });
    Ok(())
}

fn parse_memory_read_port(
    lhs: &str,
    rhs: &str,
    module: &mut FrontendModule,
    widths: &mut HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
) -> Result<(), String> {
    let rest = rhs.trim_start_matches("seq.firmem.read_port ").trim();
    let (before_type, _) = split_once_required(rest, ':', "seq.firmem.read_port")?;
    let (target_text, clock_text) = before_type
        .split_once(", clock ")
        .ok_or_else(|| format!("Invalid seq.firmem.read_port syntax: {}", rhs))?;
    let (clock, enable) = memory_port_controls(clock_text, widths, clock_aliases)?;
    let (memory_name, addr_text) = parse_memory_access_target(target_text.trim())?;
    let memory = module
        .memories
        .iter()
        .find(|memory| memory.name == memory_name)
        .ok_or_else(|| format!("Unknown memory {} referenced by read port", memory_name))?;

    append_net(&mut module.nets, lhs, memory.width);
    widths.insert(lhs.to_string(), memory.width);
    let addr = operand_expr(
        &addr_text,
        widths,
        Some(memory_addr_width(memory.depth)),
        clock_aliases,
    )?;
    if memory.read_latency == 0 {
        let mut expr = memory_read_expr(&memory_name, addr, memory.width);
        if let Some(condition) = enable {
            expr = mux_expr(
                condition,
                expr,
                literal_expr("0", memory.width),
                memory.width,
            );
        }
        append_assign(
            &mut module.assigns,
            FrontendAssign {
                target: lhs.to_string(),
                expr,
            },
        );
    } else {
        module.sync_read_ports.push(FrontendSyncReadPort {
            memory: memory_name,
            clock,
            addr,
            data: lhs.to_string(),
            enable,
        });
    }
    Ok(())
}

fn parse_hw_instance(
    lhs_values: &[String],
    rhs: &str,
    module: &mut FrontendModule,
    widths: &mut HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
) -> Result<(), String> {
    let rest = rhs.trim_start_matches("hw.instance ").trim();
    let (instance_name, after_name) = parse_quoted_string(rest)?;
    let after_name = after_name.trim();
    let at_pos = after_name
        .find('@')
        .ok_or_else(|| format!("Missing instance target in {}", rhs))?;
    let after_at = &after_name[at_pos + 1..];
    let open_paren = after_at
        .find('(')
        .ok_or_else(|| format!("Missing instance inputs in {}", rhs))?;
    let module_and_params = after_at[..open_paren].trim();
    let module_name = module_and_params
        .split('<')
        .next()
        .unwrap_or("")
        .trim()
        .to_string();
    if module_name.is_empty() {
        return Err(format!("Missing instance module name in {}", rhs));
    }

    let input_close = matching_delimiter(after_at, open_paren, '(', ')')
        .ok_or_else(|| format!("Unterminated instance input list in {}", rhs))?;
    let inputs_text = &after_at[open_paren + 1..input_close];
    let after_inputs = after_at[input_close + 1..].trim();
    let outputs_open = after_inputs
        .find('(')
        .ok_or_else(|| format!("Missing instance outputs in {}", rhs))?;
    let outputs_close = matching_delimiter(after_inputs, outputs_open, '(', ')')
        .ok_or_else(|| format!("Unterminated instance output list in {}", rhs))?;
    let outputs_text = &after_inputs[outputs_open + 1..outputs_close];

    let mut connections = Vec::new();

    for input in split_top_level(inputs_text, ',') {
        if input.trim().is_empty() {
            continue;
        }
        let (first_colon, last_colon) = first_and_last_colon(&input)
            .ok_or_else(|| format!("Invalid instance input entry {}", input))?;
        let port_name = input[..first_colon].trim().to_string();
        let value_text = input[first_colon + 1..last_colon].trim();
        let type_text = input[last_colon + 1..].trim();
        reject_aggregate_type(type_text, "hw.instance input")?;
        let width = parse_scalar_width(type_text)?;
        connections.push(FrontendInstanceConnection {
            port_name,
            direction: "in".to_string(),
            signal_name: String::new(),
            expr: Some(operand_expr(value_text, widths, Some(width), clock_aliases)?),
            width,
        });
    }

    let outputs = split_top_level(outputs_text, ',');
    if !lhs_values.is_empty() && lhs_values.len() != outputs.len() {
        return Err(format!(
            "Instance output/result count mismatch for {}: {} outputs, {} values",
            instance_name,
            outputs.len(),
            lhs_values.len()
        ));
    }

    for (idx, output) in outputs.into_iter().enumerate() {
        if output.trim().is_empty() {
            continue;
        }
        let (port_name, type_text) = split_once_required(output.trim(), ':', "hw.instance output")?;
        reject_aggregate_type(type_text.trim(), "hw.instance output")?;
        let width = parse_scalar_width(type_text.trim())?;
        let signal_name = lhs_values
            .get(idx)
            .cloned()
            .unwrap_or_else(|| format!("{}_{}", instance_name, port_name.trim()));
        append_net(&mut module.nets, &signal_name, width);
        widths.insert(signal_name.clone(), width);
        connections.push(FrontendInstanceConnection {
            port_name: port_name.trim().to_string(),
            direction: "out".to_string(),
            signal_name,
            expr: None,
            width,
        });
    }

    module.instances.push(FrontendInstance {
        name: instance_name,
        module_name,
        connections,
    });
    Ok(())
}

fn flatten_modules(modules: &[FrontendModule], top_name: &str) -> Result<FrontendModule, String> {
    let module_index = modules
        .iter()
        .cloned()
        .map(|module| (module.name.clone(), module))
        .collect::<HashMap<_, _>>();
    let top_module = module_index
        .get(top_name)
        .cloned()
        .ok_or_else(|| format!("Top module '{}' not found in MLIR package", top_name))?;

    let mut state = FlatState {
        ports: top_module.ports.clone(),
        nets: Vec::new(),
        net_names: HashSet::new(),
        regs: Vec::new(),
        reg_names: HashSet::new(),
        assigns: Vec::new(),
        processes: Vec::new(),
        memories: Vec::new(),
        memory_names: HashSet::new(),
        write_ports: Vec::new(),
        sync_read_ports: Vec::new(),
    };

    flatten_into(&top_module, "", &module_index, &mut state)?;

    Ok(FrontendModule {
        name: top_module.name,
        ports: state.ports,
        nets: state.nets,
        regs: state.regs,
        assigns: state.assigns,
        processes: state.processes,
        instances: Vec::new(),
        memories: state.memories,
        write_ports: state.write_ports,
        sync_read_ports: state.sync_read_ports,
    })
}

fn flatten_into(
    module: &FrontendModule,
    prefix: &str,
    module_index: &HashMap<String, FrontendModule>,
    state: &mut FlatState,
) -> Result<(), String> {
    for net in &module.nets {
        append_flat_net(state, prefix_net(net, prefix));
    }
    for reg in &module.regs {
        append_flat_reg(state, prefix_reg(reg, prefix));
    }
    for assign in &module.assigns {
        append_flat_assign(state, prefix_assign(assign, prefix));
    }
    for process in &module.processes {
        state.processes.push(prefix_process(process, prefix));
    }
    for memory in &module.memories {
        append_flat_memory(state, prefix_memory(memory, prefix));
    }
    for write_port in &module.write_ports {
        state.write_ports.push(prefix_write_port(write_port, prefix));
    }
    for read_port in &module.sync_read_ports {
        state.sync_read_ports.push(prefix_sync_read_port(read_port, prefix));
    }

    if !prefix.is_empty() {
        for port in module.ports.iter().filter(|port| port.direction == "out") {
            ensure_net_present(state, &format!("{}__{}", prefix, port.name), port.width);
        }
    }

    let child_ports_by_module = module_index
        .iter()
        .map(|(name, module)| {
            (
                name.clone(),
                module
                    .ports
                    .iter()
                    .cloned()
                    .map(|port| (port.name.clone(), port))
                    .collect::<HashMap<_, _>>(),
            )
        })
        .collect::<HashMap<_, _>>();

    for instance in &module.instances {
        let child = module_index
            .get(&instance.module_name)
            .cloned()
            .ok_or_else(|| format!("Missing MLIR module definition for instance target '{}'", instance.module_name))?;
        let inst_prefix = if prefix.is_empty() {
            instance.name.clone()
        } else {
            format!("{}__{}", prefix, instance.name)
        };

        flatten_into(&child, &inst_prefix, module_index, state)?;

        let child_ports = child_ports_by_module
            .get(&child.name)
            .ok_or_else(|| format!("Missing port metadata for child module {}", child.name))?;
        let mut connected_ports = HashSet::<String>::new();

        for connection in &instance.connections {
            connected_ports.insert(connection.port_name.clone());
            let port_width = child_ports
                .get(&connection.port_name)
                .map(|port| port.width)
                .unwrap_or(connection.width);
            let child_signal = format!("{}__{}", inst_prefix, connection.port_name);

            if connection.direction == "out" {
                let parent_target = prefixed_target_name(&connection.signal_name, prefix);
                if let Some(target) = parent_target {
                    append_flat_assign(
                        state,
                        FrontendAssign {
                            target,
                            expr: signal_expr(&child_signal, port_width),
                        },
                    );
                }
            } else if let Some(expr) = &connection.expr {
                append_flat_assign(
                    state,
                    FrontendAssign {
                        target: child_signal.clone(),
                        expr: prefix_expr(expr, prefix),
                    },
                );
            }

            ensure_net_present(state, &child_signal, port_width);
        }
    }

    Ok(())
}

fn prefix_net(net: &FrontendNet, prefix: &str) -> FrontendNet {
    if prefix.is_empty() {
        return net.clone();
    }

    FrontendNet {
        name: format!("{}__{}", prefix, net.name),
        width: net.width,
    }
}

fn prefix_reg(reg: &FrontendReg, prefix: &str) -> FrontendReg {
    if prefix.is_empty() {
        return reg.clone();
    }

    FrontendReg {
        name: format!("{}__{}", prefix, reg.name),
        width: reg.width,
        reset_value: reg.reset_value.clone(),
    }
}

fn prefix_assign(assign: &FrontendAssign, prefix: &str) -> FrontendAssign {
    if prefix.is_empty() {
        return assign.clone();
    }

    FrontendAssign {
        target: format!("{}__{}", prefix, assign.target),
        expr: prefix_expr(&assign.expr, prefix),
    }
}

fn prefix_process(process: &FrontendProcess, prefix: &str) -> FrontendProcess {
    if prefix.is_empty() {
        return process.clone();
    }

    FrontendProcess {
        name: format!("{}__{}", prefix, process.name),
        clock: process
            .clock
            .as_ref()
            .map(|clock| format!("{}__{}", prefix, clock)),
        clocked: process.clocked,
        async_reset: process.async_reset.as_ref().map(|(signal, clear)| {
            (format!("{prefix}__{signal}"), clear.clone())
        }),
        statements: process
            .statements
            .iter()
            .map(|statement| FrontendSeqAssign {
                target: format!("{}__{}", prefix, statement.target),
                expr: prefix_expr(&statement.expr, prefix),
            })
            .collect(),
    }
}

fn prefix_memory(memory: &FrontendMemory, prefix: &str) -> FrontendMemory {
    if prefix.is_empty() {
        return memory.clone();
    }

    FrontendMemory {
        name: format!("{}__{}", prefix, memory.name),
        depth: memory.depth,
        width: memory.width,
        read_latency: memory.read_latency,
        initial_data: memory.initial_data.clone(),
    }
}

fn prefix_write_port(port: &FrontendWritePort, prefix: &str) -> FrontendWritePort {
    if prefix.is_empty() {
        return port.clone();
    }

    FrontendWritePort {
        memory: format!("{}__{}", prefix, port.memory),
        clock: format!("{}__{}", prefix, port.clock),
        addr: prefix_expr(&port.addr, prefix),
        data: prefix_expr(&port.data, prefix),
        enable: prefix_expr(&port.enable, prefix),
    }
}

fn prefix_sync_read_port(port: &FrontendSyncReadPort, prefix: &str) -> FrontendSyncReadPort {
    if prefix.is_empty() {
        return port.clone();
    }

    FrontendSyncReadPort {
        memory: format!("{}__{}", prefix, port.memory),
        clock: format!("{}__{}", prefix, port.clock),
        addr: prefix_expr(&port.addr, prefix),
        data: format!("{}__{}", prefix, port.data),
        enable: port.enable.as_ref().map(|enable| prefix_expr(enable, prefix)),
    }
}

fn prefixed_target_name(signal_name: &str, prefix: &str) -> Option<String> {
    if signal_name.is_empty() {
        return None;
    }
    Some(if prefix.is_empty() {
        signal_name.to_string()
    } else {
        format!("{}__{}", prefix, signal_name)
    })
}

fn append_flat_net(state: &mut FlatState, net: FrontendNet) {
    if state.net_names.insert(net.name.clone()) {
        state.nets.push(net);
    }
}

fn append_flat_reg(state: &mut FlatState, reg: FrontendReg) {
    if state.reg_names.insert(reg.name.clone()) {
        state.regs.push(reg);
    }
}

fn append_flat_memory(state: &mut FlatState, memory: FrontendMemory) {
    if state.memory_names.insert(memory.name.clone()) {
        state.memories.push(memory);
    }
}

fn append_flat_assign(state: &mut FlatState, assign: FrontendAssign) {
    append_assign(&mut state.assigns, assign);
}

fn ensure_net_present(state: &mut FlatState, name: &str, width: usize) {
    if state.net_names.contains(name) || state.reg_names.contains(name) {
        return;
    }
    state.net_names.insert(name.to_string());
    state.nets.push(FrontendNet {
        name: name.to_string(),
        width,
    });
}

fn prefix_expr(expr: &Value, prefix: &str) -> Value {
    if prefix.is_empty() {
        return expr.clone();
    }

    let Some(obj) = expr.as_object() else {
        return expr.clone();
    };

    match obj.get("kind").and_then(Value::as_str).unwrap_or("") {
        "signal" => signal_expr(&format!("{}__{}", prefix, value_to_string(obj.get("name"))), value_to_usize(obj.get("width"))),
        "literal" => expr.clone(),
        "unary" => unary_expr(
            &value_to_string(obj.get("op")),
            prefix_expr(obj.get("operand").unwrap_or(&Value::Null), prefix),
            value_to_usize(obj.get("width")),
        ),
        "binary" => binary_expr(
            &value_to_string(obj.get("op")),
            prefix_expr(obj.get("left").unwrap_or(&Value::Null), prefix),
            prefix_expr(obj.get("right").unwrap_or(&Value::Null), prefix),
            value_to_usize(obj.get("width")),
        ),
        "mux" => mux_expr(
            prefix_expr(obj.get("condition").unwrap_or(&Value::Null), prefix),
            prefix_expr(obj.get("when_true").unwrap_or(&Value::Null), prefix),
            prefix_expr(obj.get("when_false").unwrap_or(&Value::Null), prefix),
            value_to_usize(obj.get("width")),
        ),
        "slice" => slice_expr(
            prefix_expr(obj.get("base").unwrap_or(&Value::Null), prefix),
            value_to_usize(obj.get("range_begin")),
            value_to_usize(obj.get("width")),
        ),
        "concat" => concat_expr(
            array_field(obj, "parts")
                .iter()
                .map(|part| prefix_expr(part, prefix))
                .collect(),
            value_to_usize(obj.get("width")),
        ),
        "resize" => resize_expr(
            prefix_expr(obj.get("expr").unwrap_or(&Value::Null), prefix),
            value_to_usize(obj.get("width")),
        ),
        "memory_read" => memory_read_expr(
            &format!("{}__{}", prefix, value_to_string(obj.get("memory"))),
            prefix_expr(obj.get("addr").unwrap_or(&Value::Null), prefix),
            value_to_usize(obj.get("width")),
        ),
        _ => expr.clone(),
    }
}

fn module_to_value(module: &FrontendModule) -> Value {
    let mut out = Map::new();
    out.insert("name".to_string(), Value::String(module.name.clone()));
    out.insert(
        "ports".to_string(),
        Value::Array(
            module
                .ports
                .iter()
                .map(|port| {
                    let mut value = Map::new();
                    value.insert("name".to_string(), Value::String(port.name.clone()));
                    value.insert("direction".to_string(), Value::String(port.direction.clone()));
                    value.insert("width".to_string(), Value::from(port.width as u64));
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "nets".to_string(),
        Value::Array(
            module
                .nets
                .iter()
                .map(|net| {
                    let mut value = Map::new();
                    value.insert("name".to_string(), Value::String(net.name.clone()));
                    value.insert("width".to_string(), Value::from(net.width as u64));
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "regs".to_string(),
        Value::Array(
            module
                .regs
                .iter()
                .map(|reg| {
                    let mut value = Map::new();
                    value.insert("name".to_string(), Value::String(reg.name.clone()));
                    value.insert("width".to_string(), Value::from(reg.width as u64));
                    if let Some(reset_value) = &reg.reset_value {
                        value.insert("reset_value".to_string(), reset_value.clone());
                    }
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "assigns".to_string(),
        Value::Array(
            module
                .assigns
                .iter()
                .map(|assign| {
                    let mut value = Map::new();
                    value.insert("target".to_string(), Value::String(assign.target.clone()));
                    value.insert("expr".to_string(), assign.expr.clone());
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "processes".to_string(),
        Value::Array(
            module
                .processes
                .iter()
                .map(|process| {
                    let mut value = Map::new();
                    value.insert("name".to_string(), Value::String(process.name.clone()));
                    value.insert(
                        "clock".to_string(),
                        process
                            .clock
                            .as_ref()
                            .map(|clock| Value::String(clock.clone()))
                            .unwrap_or(Value::Null),
                    );
                    if let Some((signal, clear)) = &process.async_reset {
                        // A scalar firreg has exactly one target.
                        let target = &process.statements[0].target;
                        value.insert("async_reset".to_string(), serde_json::json!({
                            "signal": signal, "values": { (target): clear }
                        }));
                    }
                    value.insert("clocked".to_string(), Value::Bool(process.clocked));
                    value.insert(
                        "statements".to_string(),
                        Value::Array(
                            process
                                .statements
                                .iter()
                                .map(|statement| {
                                    let mut statement_value = Map::new();
                                    statement_value.insert("target".to_string(), Value::String(statement.target.clone()));
                                    statement_value.insert("expr".to_string(), statement.expr.clone());
                                    Value::Object(statement_value)
                                })
                                .collect(),
                        ),
                    );
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "memories".to_string(),
        Value::Array(
            module
                .memories
                .iter()
                .map(|memory| {
                    let mut value = Map::new();
                    value.insert("name".to_string(), Value::String(memory.name.clone()));
                    value.insert("depth".to_string(), Value::from(memory.depth as u64));
                    value.insert("width".to_string(), Value::from(memory.width as u64));
                    if !memory.initial_data.is_empty() {
                        value.insert("initial_data".to_string(), Value::Array(memory.initial_data.clone()));
                    }
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "write_ports".to_string(),
        Value::Array(
            module
                .write_ports
                .iter()
                .map(|port| {
                    let mut value = Map::new();
                    value.insert("memory".to_string(), Value::String(port.memory.clone()));
                    value.insert("clock".to_string(), Value::String(port.clock.clone()));
                    value.insert("addr".to_string(), port.addr.clone());
                    value.insert("data".to_string(), port.data.clone());
                    value.insert("enable".to_string(), port.enable.clone());
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    out.insert(
        "sync_read_ports".to_string(),
        Value::Array(
            module
                .sync_read_ports
                .iter()
                .map(|port| {
                    let mut value = Map::new();
                    value.insert("memory".to_string(), Value::String(port.memory.clone()));
                    value.insert("clock".to_string(), Value::String(port.clock.clone()));
                    value.insert("addr".to_string(), port.addr.clone());
                    value.insert("data".to_string(), Value::String(port.data.clone()));
                    if let Some(enable) = &port.enable {
                        value.insert("enable".to_string(), enable.clone());
                    }
                    Value::Object(value)
                })
                .collect(),
        ),
    );
    Value::Object(out)
}

fn append_net(nets: &mut Vec<FrontendNet>, name: &str, width: usize) {
    if nets.iter().any(|net| net.name == name) {
        return;
    }
    nets.push(FrontendNet {
        name: name.to_string(),
        width,
    });
}

fn canonicalize_module_signal_widths(module: &mut FrontendModule) {
    let mut widths = HashMap::<String, usize>::new();
    for port in &module.ports {
        widths.insert(port.name.clone(), port.width);
    }
    for net in &module.nets {
        widths.insert(net.name.clone(), net.width);
    }
    for reg in &module.regs {
        widths.insert(reg.name.clone(), reg.width);
    }

    for assign in &mut module.assigns {
        canonicalize_expr_signal_widths(&mut assign.expr, &widths);
    }
    for process in &mut module.processes {
        for statement in &mut process.statements {
            canonicalize_expr_signal_widths(&mut statement.expr, &widths);
        }
    }
    for instance in &mut module.instances {
        for connection in &mut instance.connections {
            if let Some(expr) = &mut connection.expr {
                canonicalize_expr_signal_widths(expr, &widths);
            }
        }
    }
    for write_port in &mut module.write_ports {
        canonicalize_expr_signal_widths(&mut write_port.addr, &widths);
        canonicalize_expr_signal_widths(&mut write_port.data, &widths);
        canonicalize_expr_signal_widths(&mut write_port.enable, &widths);
    }
    for read_port in &mut module.sync_read_ports {
        canonicalize_expr_signal_widths(&mut read_port.addr, &widths);
        if let Some(enable) = &mut read_port.enable {
            canonicalize_expr_signal_widths(enable, &widths);
        }
    }
}

fn canonicalize_expr_signal_widths(expr: &mut Value, widths: &HashMap<String, usize>) {
    let Some(obj) = expr.as_object_mut() else {
        return;
    };

    match obj.get("kind").and_then(Value::as_str).unwrap_or("") {
        "signal" => {
            let Some(name) = obj.get("name").and_then(Value::as_str) else {
                return;
            };
            if let Some(&width) = widths.get(name) {
                obj.insert("width".to_string(), Value::from(width as u64));
            }
        }
        "unary" => {
            if let Some(operand) = obj.get_mut("operand") {
                canonicalize_expr_signal_widths(operand, widths);
            }
        }
        "binary" => {
            if let Some(left) = obj.get_mut("left") {
                canonicalize_expr_signal_widths(left, widths);
            }
            if let Some(right) = obj.get_mut("right") {
                canonicalize_expr_signal_widths(right, widths);
            }
        }
        "mux" => {
            if let Some(condition) = obj.get_mut("condition") {
                canonicalize_expr_signal_widths(condition, widths);
            }
            if let Some(when_true) = obj.get_mut("when_true") {
                canonicalize_expr_signal_widths(when_true, widths);
            }
            if let Some(when_false) = obj.get_mut("when_false") {
                canonicalize_expr_signal_widths(when_false, widths);
            }
        }
        "slice" => {
            if let Some(base) = obj.get_mut("base") {
                canonicalize_expr_signal_widths(base, widths);
            }
        }
        "concat" => {
            if let Some(parts) = obj.get_mut("parts").and_then(Value::as_array_mut) {
                for part in parts {
                    canonicalize_expr_signal_widths(part, widths);
                }
            }
        }
        "resize" => {
            if let Some(inner) = obj.get_mut("expr") {
                canonicalize_expr_signal_widths(inner, widths);
            }
        }
        "memory_read" => {
            if let Some(addr) = obj.get_mut("addr") {
                canonicalize_expr_signal_widths(addr, widths);
            }
        }
        _ => {}
    }
}

fn append_reg(regs: &mut Vec<FrontendReg>, name: &str, width: usize, reset_value: Option<Value>) {
    if regs.iter().any(|reg| reg.name == name) {
        return;
    }
    regs.push(FrontendReg {
        name: name.to_string(),
        width,
        reset_value,
    });
}

fn append_assign(assigns: &mut Vec<FrontendAssign>, assign: FrontendAssign) {
    if assign
        .expr
        .as_object()
        .and_then(|expr| expr.get("kind"))
        .and_then(Value::as_str)
        == Some("signal")
        && assign
            .expr
            .as_object()
            .and_then(|expr| expr.get("name"))
            .and_then(Value::as_str)
            == Some(assign.target.as_str())
    {
        return;
    }
    assigns.push(assign);
}

fn operand_expr(
    token: &str,
    widths: &HashMap<String, usize>,
    width_hint: Option<usize>,
    clock_aliases: &HashMap<String, String>,
) -> Result<Value, String> {
    let name = normalize_value_name(token);
    if name.is_empty() {
        return Err("Expected SSA value token".to_string());
    }
    let resolved_name = resolve_clock_name(&name, clock_aliases);
    let width = widths
        .get(&name)
        .copied()
        .or_else(|| widths.get(&resolved_name).copied())
        .or(width_hint)
        .unwrap_or(1);
    Ok(signal_expr(&resolved_name, width))
}

// CIRCT's optional `bin` marks two-state semantics. The runtime already
// has two-state values, so the first operand starts after this keyword.
fn comb_operands(text: &str) -> &str {
    let text = text.trim();
    match text.split_once(char::is_whitespace) {
        Some(("bin", rest)) => rest.trim_start(),
        _ => text,
    }
}

fn comb_binary_op_to_runtime_op(mlir_op: &str) -> Result<&'static str, String> {
    match mlir_op {
        "add" => Ok("+"),
        "sub" => Ok("-"),
        "mul" => Ok("*"),
        "divs" => Ok("divs"),
        "divu" => Ok("/"),
        "mods" => Ok("mods"),
        "modu" => Ok("%"),
        "and" => Ok("&"),
        "or" => Ok("|"),
        "xor" => Ok("^"),
        "shl" => Ok("<<"),
        "shrs" => Ok(">>>"),
        "shru" => Ok(">>"),
        _ => Err(format!("Unsupported comb op {}", mlir_op)),
    }
}

fn comb_op_supports_variadic_operands(mlir_op: &str) -> bool {
    matches!(mlir_op, "add" | "mul" | "and" | "or" | "xor")
}

fn icmp_predicate_to_op(pred: &str) -> Result<&'static str, String> {
    match pred {
        "eq" | "ceq" => Ok("=="),
        "ne" | "cne" => Ok("!="),
        "slt" => Ok("slt"),
        "ult" => Ok("<"),
        "sgt" => Ok("sgt"),
        "ugt" => Ok(">"),
        "sle" => Ok("sle"),
        "ule" => Ok("<="),
        "sge" => Ok("sge"),
        "uge" => Ok(">="),
        _ => Err(format!("Unsupported comb.icmp predicate {}", pred)),
    }
}

fn parse_scalar_width(ty: &str) -> Result<usize, String> {
    let trimmed = ty.trim();
    reject_aggregate_type(trimmed, "scalar type")?;
    let width_text = trimmed
        .strip_prefix('i')
        .ok_or_else(|| format!("Unsupported scalar type {}", trimmed))?;
    width_text
        .trim()
        .parse::<usize>()
        .map_err(|e| format!("Invalid scalar width {}: {}", width_text.trim(), e))
}

fn reject_aggregate_type(ty: &str, context: &str) -> Result<(), String> {
    if ty.trim().starts_with("!hw.array") {
        return Err(format!("Unsupported aggregate type in {}: {}", context, ty.trim()));
    }
    Ok(())
}

fn parse_firmem_type(ty: &str) -> Result<(usize, usize), String> {
    let trimmed = ty.trim();
    let inner = trimmed
        .strip_prefix('<')
        .and_then(|value| value.strip_suffix('>'))
        .ok_or_else(|| format!("Invalid seq.firmem type {}", trimmed))?;
    // The type can declare a mask width even when every write is a full
    // word. Actual per-port mask operands must be handled separately.
    let shape = match inner.split_once(',') {
        Some((shape, attr)) => {
            let mut parts = attr.split_whitespace();
            match (parts.next(), parts.next(), parts.next()) {
                (Some("mask"), Some(bits), None) if bits.parse::<usize>().is_ok() => shape,
                _ => return Err(format!("Invalid seq.firmem type {trimmed}")),
            }
        }
        None => inner,
    };
    let (depth_text, width_text) = shape
        .split_once('x')
        .ok_or_else(|| format!("Invalid seq.firmem shape {}", trimmed))?;
    let width = width_text
        .trim()
        .parse::<usize>()
        .map_err(|e| format!("Invalid firmem width {}: {}", width_text.trim(), e))?;
    let depth = depth_text
        .trim()
        .parse::<usize>()
        .map_err(|e| format!("Invalid firmem depth {}: {}", depth_text.trim(), e))?;
    Ok((depth, width))
}

fn parse_hw_array_type(ty: &str) -> Result<(usize, usize), String> {
    let trimmed = ty.trim();
    let inner = trimmed
        .strip_prefix("!hw.array<")
        .and_then(|value| value.strip_suffix('>'))
        .ok_or_else(|| format!("Invalid hw.array type {}", trimmed))?;
    let (len_text, elem_type) = inner
        .split_once('x')
        .ok_or_else(|| format!("Invalid hw.array shape {}", trimmed))?;
    reject_aggregate_type(elem_type.trim(), "hw.array element")?;
    let len = len_text
        .trim()
        .parse::<usize>()
        .map_err(|e| format!("Invalid hw.array length {}: {}", len_text.trim(), e))?;
    let width = parse_scalar_width(elem_type.trim())?;
    Ok((len, width))
}

fn parse_memory_access_target(text: &str) -> Result<(String, String), String> {
    let open = text
        .find('[')
        .ok_or_else(|| format!("Invalid memory access target {}", text))?;
    let close = matching_delimiter(text, open, '[', ']')
        .ok_or_else(|| format!("Unterminated memory access target {}", text))?;
    Ok((
        normalize_value_name(&text[..open]),
        text[open + 1..close].trim().to_string(),
    ))
}

fn parse_quoted_string(text: &str) -> Result<(String, &str), String> {
    let trimmed = text.trim();
    let remainder = trimmed
        .strip_prefix('"')
        .ok_or_else(|| format!("Expected quoted string in {}", text))?;
    let end = remainder
        .find('"')
        .ok_or_else(|| format!("Unterminated quoted string in {}", text))?;
    Ok((remainder[..end].to_string(), &remainder[end + 1..]))
}

fn split_once_required<'a>(text: &'a str, delimiter: char, context: &str) -> Result<(&'a str, &'a str), String> {
    split_once_top_level(text, delimiter)
        .ok_or_else(|| format!("Missing '{}' separator in {}", delimiter, context))
}

fn split_once_top_level(text: &str, delimiter: char) -> Option<(&str, &str)> {
    let mut paren_depth = 0i32;
    let mut bracket_depth = 0i32;
    let mut angle_depth = 0i32;
    let mut brace_depth = 0i32;
    let mut in_string = false;

    for (idx, ch) in text.char_indices() {
        match ch {
            '"' => in_string = !in_string,
            '(' if !in_string => paren_depth += 1,
            ')' if !in_string => paren_depth -= 1,
            '[' if !in_string => bracket_depth += 1,
            ']' if !in_string => bracket_depth -= 1,
            '<' if !in_string => angle_depth += 1,
            '>' if !in_string => angle_depth -= 1,
            '{' if !in_string => brace_depth += 1,
            '}' if !in_string => brace_depth -= 1,
            _ => {}
        }

        if ch == delimiter
            && !in_string
            && paren_depth == 0
            && bracket_depth == 0
            && angle_depth == 0
            && brace_depth == 0
        {
            return Some((&text[..idx], &text[idx + ch.len_utf8()..]));
        }
    }

    None
}

fn split_top_level(text: &str, delimiter: char) -> Vec<String> {
    let mut out = Vec::new();
    let mut start = 0usize;
    let mut paren_depth = 0i32;
    let mut bracket_depth = 0i32;
    let mut angle_depth = 0i32;
    let mut brace_depth = 0i32;
    let mut in_string = false;

    for (idx, ch) in text.char_indices() {
        match ch {
            '"' => in_string = !in_string,
            '(' if !in_string => paren_depth += 1,
            ')' if !in_string => paren_depth -= 1,
            '[' if !in_string => bracket_depth += 1,
            ']' if !in_string => bracket_depth -= 1,
            '<' if !in_string => angle_depth += 1,
            '>' if !in_string => angle_depth -= 1,
            '{' if !in_string => brace_depth += 1,
            '}' if !in_string => brace_depth -= 1,
            _ => {}
        }

        if ch == delimiter
            && !in_string
            && paren_depth == 0
            && bracket_depth == 0
            && angle_depth == 0
            && brace_depth == 0
        {
            out.push(text[start..idx].trim().to_string());
            start = idx + ch.len_utf8();
        }
    }

    if start <= text.len() {
        out.push(text[start..].trim().to_string());
    }

    out
}

fn matching_delimiter(text: &str, open_idx: usize, open: char, close: char) -> Option<usize> {
    let mut depth = 0i32;
    let mut in_string = false;

    for (idx, ch) in text.char_indices().skip_while(|(idx, _)| *idx < open_idx) {
        if ch == '"' {
            in_string = !in_string;
            continue;
        }
        if in_string {
            continue;
        }
        if ch == open {
            depth += 1;
        } else if ch == close {
            depth -= 1;
            if depth == 0 {
                return Some(idx);
            }
        }
    }

    None
}

fn brace_delta(line: &str) -> i32 {
    let code = code_for(line);
    code.chars().fold(0, |acc, ch| match ch {
        '{' => acc + 1,
        '}' => acc - 1,
        _ => acc,
    })
}

fn code_for(line: &str) -> String {
    line.split("//").next().unwrap_or("").trim().to_string()
}

fn normalize_value_name(token: &str) -> String {
    strip_trailing_attrs(token.trim())
        .trim_start_matches('%')
        .replace('.', "__")
}

fn strip_trailing_attrs(text: &str) -> String {
    let mut trimmed = text.trim().to_string();

    loop {
        let Some(open_idx) = trimmed.rfind('{') else {
            break;
        };
        let Some(close_idx) = matching_delimiter(&trimmed, open_idx, '{', '}') else {
            break;
        };
        if !trimmed[close_idx + 1..].trim().is_empty() {
            break;
        }
        trimmed = trimmed[..open_idx].trim_end().to_string();
    }

    trimmed
}

fn resolve_clock_name(token: &str, clock_aliases: &HashMap<String, String>) -> String {
    let mut current = token.to_string();
    let mut guard = 0usize;
    while let Some(next) = clock_aliases.get(&current) {
        if *next == current {
            break;
        }
        current = next.clone();
        guard += 1;
        if guard > 64 {
            break;
        }
    }
    current
}

fn first_and_last_colon(text: &str) -> Option<(usize, usize)> {
    let first = text.find(':')?;
    let last = text.rfind(':')?;
    Some((first, last))
}

fn expect_single_lhs(lhs_values: &[String], op: &str) -> Result<String, String> {
    if lhs_values.len() != 1 {
        return Err(format!("Expected single result for {}, got {}", op, lhs_values.len()));
    }
    Ok(lhs_values[0].clone())
}

fn memory_addr_width(depth: usize) -> usize {
    if depth <= 1 {
        return 1;
    }
    (usize::BITS - (depth.saturating_sub(1)).leading_zeros()) as usize
}

fn select_array_element_expr(elements: &[Value], index_expr: Value, index_width: usize, element_width: usize) -> Value {
    if elements.is_empty() {
        return literal_expr("0", element_width.max(1));
    }

    build_index_select_tree(
        elements
            .iter()
            .cloned()
            .enumerate()
            .map(|(idx, expr)| (idx, expr))
            .collect(),
        index_expr,
        index_width.max(1),
        elements[0].clone(),
        element_width,
    )
}

fn build_index_select_tree(
    entries: Vec<(usize, Value)>,
    index_expr: Value,
    index_width: usize,
    default_expr: Value,
    element_width: usize,
) -> Value {
    if entries.is_empty() {
        return default_expr;
    }

    if entries.len() == 1 {
        let (idx, element_expr) = entries[0].clone();
        let cond = binary_expr(
            "==",
            index_expr,
            literal_expr(&idx.to_string(), index_width),
            1,
        );
        return mux_expr(cond, element_expr, default_expr, element_width);
    }

    let mid = entries.len() / 2;
    let left_entries = entries[..mid].to_vec();
    let right_entries = entries[mid..].to_vec();
    let pivot = right_entries[0].0;
    let left_expr = build_index_select_tree(
        left_entries,
        index_expr.clone(),
        index_width,
        default_expr.clone(),
        element_width,
    );
    let right_expr = build_index_select_tree(
        right_entries,
        index_expr.clone(),
        index_width,
        default_expr,
        element_width,
    );
    let cond = binary_expr(
        "<",
        index_expr,
        literal_expr(&pivot.to_string(), index_width),
        1,
    );
    mux_expr(cond, left_expr, right_expr, element_width)
}

fn build_comb_replicate_expr(
    rest: &str,
    widths: &HashMap<String, usize>,
    clock_aliases: &HashMap<String, String>,
    module_name: &str,
    rhs: &str,
) -> Result<(usize, Value), String> {
    let (value_text, type_text) = split_once_required(rest, ':', "comb.replicate")?;
    let (input_ty, output_ty) = type_text
        .split_once("->")
        .ok_or_else(|| format!("Invalid comb.replicate result type in module {}: {}", module_name, rhs))?;
    let input_ty = input_ty.trim().trim_start_matches('(').trim_end_matches(')');
    reject_aggregate_type(input_ty, "comb.replicate input")?;
    reject_aggregate_type(output_ty.trim(), "comb.replicate output")?;
    let input_width = parse_scalar_width(input_ty)?;
    let width = parse_scalar_width(output_ty.trim())?;
    if input_width == 0 || width == 0 || width % input_width != 0 {
        return Err(format!("Invalid comb.replicate width relation in module {}: {}", module_name, rhs));
    }
    let repeat = width / input_width;
    Ok((
        width,
        concat_expr(
            (0..repeat)
                .map(|_| operand_expr(value_text, widths, Some(input_width), clock_aliases))
                .collect::<Result<Vec<_>, _>>()?,
            width,
        ),
    ))
}

fn literal_value_only(value: &str) -> Value {
    literal_json_value(value)
}

fn signal_expr(name: &str, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("signal".to_string()));
    out.insert("name".to_string(), Value::String(name.to_string()));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn literal_expr(value: &str, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("literal".to_string()));
    out.insert("value".to_string(), literal_json_value(value));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn literal_json_value(value: &str) -> Value {
    match value.trim() {
        "true" => Value::Bool(true),
        "false" => Value::Bool(false),
        other => Value::String(other.to_string()),
    }
}

fn unary_expr(op: &str, operand: Value, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("unary".to_string()));
    out.insert("op".to_string(), Value::String(op.to_string()));
    out.insert("operand".to_string(), operand);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn binary_expr(op: &str, left: Value, right: Value, width: usize) -> Value {
    // Reduce signed CIRCT operations to the same fixed-width primitives for
    // every engine. No host-width cast or signed host overflow is involved.
    let sign = |v: &Value| slice_expr(v.clone(), value_to_usize(v.get("width")).saturating_sub(1), 1);
    let change_sign = |v: Value, negative: Value| {
        let minus = binary_expr("-", literal_expr("0", width), v.clone(), width);
        mux_expr(negative, minus, v, width)
    };
    match op {
        "slt" | "sle" | "sgt" | "sge" => {
            let lhs_sign = sign(&left);
            let rhs_sign = sign(&right);
            let different = binary_expr("^", lhs_sign.clone(), rhs_sign.clone(), 1);
            let result_if_different = if op.starts_with("sl") { lhs_sign } else { rhs_sign };
            let pred = match op { "slt" => "<", "sle" => "<=", "sgt" => ">", _ => ">=" };
            return mux_expr(different, result_if_different, binary_expr(pred, left, right, 1), 1);
        }
        ">>>" => {
            let negative = sign(&left);
            let invert = |x| unary_expr("~", x, width);
            let shifted = binary_expr(">>", invert(left.clone()), right.clone(), width);
            return mux_expr(negative, invert(shifted), binary_expr(">>", left, right, width), width);
        }
        "divs" | "mods" => {
            let lhs_sign = sign(&left);
            let rhs_sign = sign(&right);
            let lhs = change_sign(left, lhs_sign.clone());
            let rhs = change_sign(right, rhs_sign.clone());
            let negative = if op == "mods" { lhs_sign } else { binary_expr("^", lhs_sign, rhs_sign, 1) };
            let magnitude = binary_expr(if op == "mods" { "%" } else { "/" }, lhs, rhs, width);
            return change_sign(magnitude, negative);
        }
        _ => {}
    }
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("binary".to_string()));
    out.insert("op".to_string(), Value::String(op.to_string()));
    out.insert("left".to_string(), left);
    out.insert("right".to_string(), right);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn mux_expr(condition: Value, when_true: Value, when_false: Value, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("mux".to_string()));
    out.insert("condition".to_string(), condition);
    out.insert("when_true".to_string(), when_true);
    out.insert("when_false".to_string(), when_false);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn slice_expr(base: Value, low: usize, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("slice".to_string()));
    out.insert("base".to_string(), base);
    out.insert("range_begin".to_string(), Value::from(low as u64));
    out.insert("range_end".to_string(), Value::from((low + width) as u64));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn concat_expr(parts: Vec<Value>, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("concat".to_string()));
    out.insert("parts".to_string(), Value::Array(parts));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn resize_expr(expr: Value, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("resize".to_string()));
    out.insert("expr".to_string(), expr);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn memory_read_expr(memory: &str, addr: Value, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("memory_read".to_string()));
    out.insert("memory".to_string(), Value::String(memory.to_string()));
    out.insert("addr".to_string(), addr);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

#[cfg(test)]
mod input_tests {
    use super::load_module;

    #[test]
    fn assembly_requires_the_pinned_host_compiler() {
        let mlir = b"hw.module @pass(in %x: i8, out q: i8) {\n  hw.output %x : i8\n}";
        assert!(matches!(load_module(mlir), Err(e) if e.contains("compile MLIR")));
    }
}
