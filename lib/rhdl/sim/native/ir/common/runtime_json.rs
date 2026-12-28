//! Compatibility reader for previously exported CIRCT runtime JSON v1.
//! Input expressions may be inline or interned. Only storage policy varies.
use super::model::ModuleIR;
use crate::signal_value::SignedSignalValue;
use serde::Deserialize;
use serde_json::{Map, Value};
use std::collections::HashMap;

pub(super) fn decode(payload: &[u8]) -> Result<ModuleIR, String> {
    let text = std::str::from_utf8(payload).map_err(|_| "Invalid UTF-8 in legacy model")?;
    let mut normalized = normalize(text).map_err(|e| format!("Failed to parse IR JSON: {e}"))?;
    lower_clocked_reads(&mut normalized)?;
    let mut module: ModuleIR = serde_json::from_value(normalized)
        .map_err(|e| format!("Failed to parse normalized IR payload: {e}"))?;
    module.prepare()?;
    Ok(module)
}

fn normalize(payload: &str) -> Result<Value, String> {
    let mut parser = serde_json::Deserializer::from_str(payload);
    parser.disable_recursion_limit();
    let mut root = Value::deserialize(&mut parser).map_err(|e| e.to_string())?;
    parser.end().map_err(|e| e.to_string())?;
    let version = root
        .get("circt_json_version")
        .ok_or("expected CIRCT runtime JSON payload")?;
    if version.as_u64() != Some(1) {
        return Err(format!("Unsupported circt_json_version {version}"));
    }
    let module = root
        .get_mut("modules")
        .and_then(Value::as_array_mut)
        .and_then(|modules| modules.first_mut())
        .ok_or("CIRCT payload has no modules")?;
    let Value::Object(mut module) = module.take() else {
        return Err("First CIRCT module is not an object".to_string());
    };
    let pool = module.remove("exprs").unwrap_or(Value::Array(Vec::new()));
    let Value::Array(pool) = pool else {
        return Err("Expected expression pool array".to_string());
    };
    let mut state = vec![0; pool.len()];
    // Validate the entire pool, including nodes not referenced by outputs.
    for id in 0..pool.len() {
        check_ref(id, &pool, &mut state)?;
    }
    for field in ["assigns", "processes", "write_ports", "sync_read_ports"] {
        if let Some(value) = module.get(field) {
            check_operands(value, pool.len())?;
        }
    }
    module_to_normalized_value(module, pool)
}

fn reference_id(value: &Value) -> Result<Option<usize>, String> {
    if value.get("kind").and_then(Value::as_str) != Some("expr_ref") {
        return Ok(None);
    }
    value
        .get("id")
        .and_then(Value::as_u64)
        .and_then(|id| usize::try_from(id).ok())
        .map(Some)
        .ok_or_else(|| "Invalid expression ref id".to_string())
}

fn check_ref(id: usize, pool: &[Value], state: &mut [u8]) -> Result<(), String> {
    match state.get(id) {
        None => return Err(format!("Expression ref id {id} out of range")),
        Some(1) => return Err(format!("Cyclic expression ref id {id}")),
        Some(2) => return Ok(()),
        _ => {}
    }
    state[id] = 1;
    let mut pending = vec![&pool[id]];
    while let Some(node) = pending.pop() {
        if let Some(other) = reference_id(node)? {
            check_ref(other, pool, state)?;
        } else {
            match node {
                Value::Object(obj) => pending.extend(obj.values()),
                Value::Array(items) => pending.extend(items),
                _ => {}
            }
        }
    }
    state[id] = 2;
    Ok(())
}

fn check_operands(node: &Value, len: usize) -> Result<(), String> {
    if let Some(id) = reference_id(node)? {
        if id >= len {
            return Err(format!("Expression ref id {id} out of range"));
        }
    }
    match node {
        Value::Object(obj) => obj.values().try_for_each(|v| check_operands(v, len)),
        Value::Array(items) => items.iter().try_for_each(|v| check_operands(v, len)),
        _ => Ok(()),
    }
}

fn module_to_normalized_value(
    mut module_obj: Map<String, Value>,
    mut normalized_exprs: Vec<Value>,
) -> Result<Value, String> {
    // References have already been validated. Preserve indices while
    // releasing each original expression as its replacement is built.
    for expr in &mut normalized_exprs {
        *expr = expr_to_normalized_value(Some(expr))?;
    }
    let mut out = Map::new();
    out.insert(
        "name".to_string(),
        Value::String(value_to_string(module_obj.get("name"))),
    );
    out.insert(
        "ports".to_string(),
        Value::Array(
            take_array(&mut module_obj, "ports")
                .into_iter()
                .map(|v| port_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert(
        "nets".to_string(),
        Value::Array(
            take_array(&mut module_obj, "nets")
                .into_iter()
                .map(|v| net_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert(
        "regs".to_string(),
        Value::Array(
            take_array(&mut module_obj, "regs")
                .into_iter()
                .map(|v| reg_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert(
        "assigns".to_string(),
        Value::Array(
            take_array(&mut module_obj, "assigns")
                .into_iter()
                .map(|v| assign_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert(
        "processes".to_string(),
        Value::Array(
            take_array(&mut module_obj, "processes")
                .into_iter()
                .map(|v| process_to_normalized_value(&v, &mut normalized_exprs))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert("exprs".to_string(), Value::Array(normalized_exprs));
    out.insert(
        "memories".to_string(),
        Value::Array(
            take_array(&mut module_obj, "memories")
                .into_iter()
                .map(|v| memory_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert(
        "write_ports".to_string(),
        Value::Array(
            take_array(&mut module_obj, "write_ports")
                .into_iter()
                .map(|v| write_port_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    out.insert(
        "sync_read_ports".to_string(),
        Value::Array(
            take_array(&mut module_obj, "sync_read_ports")
                .into_iter()
                .map(|v| sync_read_port_to_normalized_value(&v))
                .collect::<Result<Vec<_>, _>>()?,
        ),
    );
    Ok(Value::Object(out))
}

fn port_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "port")?;
    let mut out = Map::new();
    out.insert(
        "name".to_string(),
        Value::String(value_to_string(obj.get("name"))),
    );
    out.insert(
        "direction".to_string(),
        Value::String(value_to_string(obj.get("direction"))),
    );
    out.insert(
        "width".to_string(),
        Value::from(value_to_u64(obj.get("width"))),
    );
    Ok(Value::Object(out))
}

fn net_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "net")?;
    let mut out = Map::new();
    out.insert(
        "name".to_string(),
        Value::String(value_to_string(obj.get("name"))),
    );
    out.insert(
        "width".to_string(),
        Value::from(value_to_u64(obj.get("width"))),
    );
    Ok(Value::Object(out))
}

fn reg_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "reg")?;
    let mut out = Map::new();
    out.insert(
        "name".to_string(),
        Value::String(value_to_string(obj.get("name"))),
    );
    out.insert(
        "width".to_string(),
        Value::from(value_to_u64(obj.get("width"))),
    );
    if let Some(reset_value) = obj.get("reset_value") {
        if !reset_value.is_null() {
            out.insert("reset_value".to_string(), reset_value.clone());
        }
    }
    Ok(Value::Object(out))
}

fn assign_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "assign")?;
    let mut out = Map::new();
    out.insert(
        "target".to_string(),
        Value::String(value_to_string(obj.get("target"))),
    );
    out.insert(
        "expr".to_string(),
        expr_to_normalized_value(obj.get("expr"))?,
    );
    Ok(Value::Object(out))
}

fn process_to_normalized_value(
    value: &Value,
    normalized_exprs: &mut Vec<Value>,
) -> Result<Value, String> {
    let obj = as_object(value, "process")?;
    let mut out = Map::new();
    out.insert(
        "name".to_string(),
        Value::String(value_to_string(obj.get("name"))),
    );
    out.insert(
        "clock".to_string(),
        obj.get("clock")
            .map(|v| {
                if v.is_null() {
                    Value::Null
                } else {
                    Value::String(value_to_string(Some(v)))
                }
            })
            .unwrap_or(Value::Null),
    );
    out.insert(
        "clocked".to_string(),
        Value::Bool(value_to_bool(obj.get("clocked"))),
    );
    if let Some(reset) = obj.get("async_reset") {
        out.insert("async_reset".to_string(), reset.clone());
    }
    out.insert(
        "statements".to_string(),
        Value::Array(flatten_statements(
            array_field(obj, "statements"),
            normalized_exprs,
        )?),
    );
    Ok(Value::Object(out))
}

fn flatten_statements(
    statements: &[Value],
    normalized_exprs: &mut Vec<Value>,
) -> Result<Vec<Value>, String> {
    let mut out = Vec::new();
    let mut effective_targets = HashMap::new();
    flatten_statements_with_guard(
        statements,
        None,
        &mut out,
        &mut effective_targets,
        normalized_exprs,
    )?;
    Ok(out)
}

fn flatten_statements_with_guard(
    statements: &[Value],
    guard: Option<Value>,
    out: &mut Vec<Value>,
    effective_targets: &mut HashMap<String, Value>,
    normalized_exprs: &mut Vec<Value>,
) -> Result<(), String> {
    for stmt in statements {
        let stmt_obj = as_object(stmt, "statement")?;
        match stmt_obj.get("kind").and_then(Value::as_str).unwrap_or("") {
            "seq_assign" => {
                let target = value_to_string(stmt_obj.get("target"));
                let assigned_expr = expr_to_normalized_value(stmt_obj.get("expr"))?;
                let width = expr_width(Some(&assigned_expr)).unwrap_or(8);
                let prior_expr = effective_targets
                    .get(&target)
                    .cloned()
                    .unwrap_or_else(|| signal_expr(target.clone(), width));
                let expr = match &guard {
                    Some(path_guard) => {
                        mux_expr(path_guard.clone(), assigned_expr, prior_expr, width)
                    }
                    None => assigned_expr,
                };
                let pooled_expr = intern_expr(expr, normalized_exprs);
                effective_targets.insert(target.clone(), pooled_expr.clone());
                let mut seq = Map::new();
                seq.insert("target".to_string(), Value::String(target));
                seq.insert("expr".to_string(), pooled_expr);
                out.push(Value::Object(seq));
            }
            "if" => flatten_if(
                stmt_obj,
                guard.clone(),
                out,
                effective_targets,
                normalized_exprs,
            )?,
            kind => return Err(format!("Unsupported CIRCT runtime statement kind {kind:?}")),
        }
    }
    Ok(())
}

fn combine_path_guard(
    guard: Option<Value>,
    cond: Value,
    normalized_exprs: &mut Vec<Value>,
) -> Value {
    let combined = match guard {
        Some(path_guard) => binary_expr("&", path_guard, cond, 1),
        None => cond,
    };
    intern_expr(combined, normalized_exprs)
}

fn flatten_if(
    if_obj: &Map<String, Value>,
    guard: Option<Value>,
    out: &mut Vec<Value>,
    effective_targets: &mut HashMap<String, Value>,
    normalized_exprs: &mut Vec<Value>,
) -> Result<(), String> {
    let cond = expr_to_normalized_value(if_obj.get("condition"))?;
    let then_guard = combine_path_guard(guard.clone(), cond.clone(), normalized_exprs);
    flatten_statements_with_guard(
        array_field(if_obj, "then_statements"),
        Some(then_guard),
        out,
        effective_targets,
        normalized_exprs,
    )?;

    let else_cond = intern_expr(
        binary_expr("^", cond, literal_expr(1, 1), 1),
        normalized_exprs,
    );
    let else_guard = combine_path_guard(guard, else_cond, normalized_exprs);
    flatten_statements_with_guard(
        array_field(if_obj, "else_statements"),
        Some(else_guard),
        out,
        effective_targets,
        normalized_exprs,
    )?;

    Ok(())
}

fn memory_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "memory")?;
    let mut out = Map::new();
    out.insert(
        "name".to_string(),
        Value::String(value_to_string(obj.get("name"))),
    );
    out.insert(
        "depth".to_string(),
        Value::from(value_to_u64(obj.get("depth"))),
    );
    out.insert(
        "width".to_string(),
        Value::from(value_to_u64(obj.get("width"))),
    );
    if let Some(initial_data) = obj.get("initial_data") {
        if !initial_data.is_null() {
            out.insert("initial_data".to_string(), initial_data.clone());
        }
    }
    Ok(Value::Object(out))
}

fn write_port_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "write_port")?;
    let mut out = Map::new();
    out.insert(
        "memory".to_string(),
        Value::String(value_to_string(obj.get("memory"))),
    );
    out.insert(
        "clock".to_string(),
        Value::String(value_to_string(obj.get("clock"))),
    );
    out.insert(
        "addr".to_string(),
        expr_to_normalized_value(obj.get("addr"))?,
    );
    out.insert(
        "data".to_string(),
        expr_to_normalized_value(obj.get("data"))?,
    );
    out.insert(
        "enable".to_string(),
        expr_to_normalized_value(obj.get("enable"))?,
    );
    Ok(Value::Object(out))
}

fn sync_read_port_to_normalized_value(value: &Value) -> Result<Value, String> {
    let obj = as_object(value, "sync_read_port")?;
    let mut out = Map::new();
    out.insert(
        "memory".to_string(),
        Value::String(value_to_string(obj.get("memory"))),
    );
    out.insert(
        "clock".to_string(),
        Value::String(value_to_string(obj.get("clock"))),
    );
    out.insert(
        "addr".to_string(),
        expr_to_normalized_value(obj.get("addr"))?,
    );
    out.insert(
        "data".to_string(),
        Value::String(value_to_string(obj.get("data"))),
    );
    if let Some(enable) = obj.get("enable") {
        if !enable.is_null() {
            out.insert(
                "enable".to_string(),
                expr_to_normalized_value(Some(enable))?,
            );
        }
    }
    Ok(Value::Object(out))
}

fn expr_to_normalized_value(expr: Option<&Value>) -> Result<Value, String> {
    let Some(value) = expr else {
        return Err("Missing CIRCT runtime expression".to_string());
    };
    let obj = as_object(value, "expression")?;

    let expr_kind = obj.get("kind").and_then(Value::as_str).unwrap_or("");

    match expr_kind {
        "signal" => Ok(signal_expr(
            value_to_string(obj.get("name")),
            value_to_usize(obj.get("width")),
        )),
        "literal" => Ok(literal_expr_from_json(
            obj.get("value"),
            value_to_usize(obj.get("width")),
        )),
        "expr_ref" => {
            let mut out = Map::new();
            out.insert("kind".to_string(), Value::String("expr_ref".to_string()));
            out.insert("id".to_string(), Value::from(value_to_u64(obj.get("id"))));
            out.insert(
                "width".to_string(),
                Value::from(value_to_u64(obj.get("width"))),
            );
            Ok(Value::Object(out))
        }
        "unary" => Ok(unary_expr(
            &value_to_string(obj.get("op")),
            expr_to_normalized_value(obj.get("operand"))?,
            value_to_usize(obj.get("width")),
        )),
        "binary" => Ok(binary_expr(
            &value_to_string(obj.get("op")),
            expr_to_normalized_value(obj.get("left"))?,
            expr_to_normalized_value(obj.get("right"))?,
            value_to_usize(obj.get("width")),
        )),
        "mux" => Ok(mux_expr(
            expr_to_normalized_value(obj.get("condition"))?,
            expr_to_normalized_value(obj.get("when_true"))?,
            expr_to_normalized_value(obj.get("when_false"))?,
            value_to_usize(obj.get("width")),
        )),
        "slice" => {
            let begin = value_to_i64(obj.get("range_begin"));
            let end = value_to_i64(obj.get("range_end"));
            let low = begin.min(end);
            let high = begin.max(end);
            let mut out = Map::new();
            out.insert("kind".to_string(), Value::String("slice".to_string()));
            out.insert(
                "base".to_string(),
                expr_to_normalized_value(obj.get("base"))?,
            );
            out.insert("range_begin".to_string(), Value::from(low));
            out.insert("range_end".to_string(), Value::from(high));
            out.insert(
                "width".to_string(),
                Value::from(value_to_u64(obj.get("width"))),
            );
            Ok(Value::Object(out))
        }
        "concat" => {
            let mut out = Map::new();
            out.insert("kind".to_string(), Value::String("concat".to_string()));
            out.insert(
                "parts".to_string(),
                Value::Array(
                    array_field(obj, "parts")
                        .iter()
                        .map(|part| expr_to_normalized_value(Some(part)))
                        .collect::<Result<Vec<_>, _>>()?,
                ),
            );
            out.insert(
                "width".to_string(),
                Value::from(value_to_u64(obj.get("width"))),
            );
            Ok(Value::Object(out))
        }
        "resize" => {
            let mut out = Map::new();
            out.insert("kind".to_string(), Value::String("resize".to_string()));
            out.insert(
                "expr".to_string(),
                expr_to_normalized_value(obj.get("expr"))?,
            );
            out.insert(
                "width".to_string(),
                Value::from(value_to_u64(obj.get("width"))),
            );
            Ok(Value::Object(out))
        }
        "memory_read" => {
            let mut out = Map::new();
            out.insert("kind".to_string(), Value::String("memory_read".to_string()));
            out.insert(
                "memory".to_string(),
                Value::String(value_to_string(obj.get("memory"))),
            );
            out.insert(
                "addr".to_string(),
                expr_to_normalized_value(obj.get("addr"))?,
            );
            out.insert(
                "width".to_string(),
                Value::from(value_to_u64(obj.get("width"))),
            );
            Ok(Value::Object(out))
        }
        "case" => lower_case_expr(obj),
        _ => Err(format!(
            "Unsupported CIRCT runtime expression kind {expr_kind:?}"
        )),
    }
}

fn lower_case_expr(case_obj: &Map<String, Value>) -> Result<Value, String> {
    let selector = expr_to_normalized_value(case_obj.get("selector"))?;
    let width = value_to_usize(case_obj.get("width"));
    let default_expr = if let Some(default_value) = case_obj.get("default") {
        if !default_value.is_null() {
            expr_to_normalized_value(Some(default_value))?
        } else {
            literal_expr(0, width.max(1))
        }
    } else {
        literal_expr(0, width.max(1))
    };

    let mut result = default_expr;

    if let Some(cases_obj) = case_obj.get("cases").and_then(Value::as_object) {
        for (raw_values, raw_expr) in cases_obj {
            let values = parse_case_values(raw_values);
            if values.is_empty() {
                continue;
            }
            for value in values {
                let cond = binary_expr(
                    "==",
                    selector.clone(),
                    literal_expr(value, expr_width(Some(&selector)).unwrap_or(1)),
                    1,
                );
                result = mux_expr(
                    cond,
                    expr_to_normalized_value(Some(raw_expr))?,
                    result,
                    width.max(1),
                );
            }
        }
    }

    Ok(result)
}

fn parse_case_values(raw: &str) -> Vec<SignedSignalValue> {
    let text = raw.trim();
    if text.is_empty() {
        return Vec::new();
    }

    if text.starts_with('[') && text.ends_with(']') {
        let inner = &text[1..text.len() - 1];
        return inner
            .split(',')
            .filter_map(|v| v.trim().parse::<SignedSignalValue>().ok())
            .collect();
    }

    text.parse::<SignedSignalValue>().ok().into_iter().collect()
}

fn as_object<'a>(value: &'a Value, what: &str) -> Result<&'a Map<String, Value>, String> {
    value
        .as_object()
        .ok_or_else(|| format!("Expected {} object", what))
}

fn take_array(obj: &mut Map<String, Value>, key: &str) -> Vec<Value> {
    match obj.remove(key) {
        Some(Value::Array(values)) => values,
        _ => Vec::new(),
    }
}

fn array_field<'a>(obj: &'a Map<String, Value>, key: &str) -> &'a [Value] {
    obj.get(key)
        .and_then(Value::as_array)
        .map(Vec::as_slice)
        .unwrap_or_default()
}

fn value_to_string(value: Option<&Value>) -> String {
    match value {
        Some(Value::String(s)) => s.clone(),
        Some(v) => match v {
            Value::Null => String::new(),
            Value::Number(n) => n.to_string(),
            Value::Bool(b) => {
                if *b {
                    "true".to_string()
                } else {
                    "false".to_string()
                }
            }
            _ => String::new(),
        },
        None => String::new(),
    }
}

fn value_to_bool(value: Option<&Value>) -> bool {
    match value {
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_u64().unwrap_or(0) != 0,
        Some(Value::String(s)) => s == "true" || s == "1",
        _ => false,
    }
}

fn value_to_u64(value: Option<&Value>) -> u64 {
    value_to_i64(value).max(0) as u64
}

fn value_to_usize(value: Option<&Value>) -> usize {
    value_to_u64(value) as usize
}

fn value_to_i64(value: Option<&Value>) -> i64 {
    match value {
        Some(Value::Number(n)) => n.as_i64().unwrap_or_else(|| n.as_u64().unwrap_or(0) as i64),
        Some(Value::String(s)) => s.parse::<i64>().unwrap_or(0),
        Some(Value::Bool(b)) => {
            if *b {
                1
            } else {
                0
            }
        }
        _ => 0,
    }
}

fn literal_expr(value: SignedSignalValue, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("literal".to_string()));
    out.insert("value".to_string(), Value::String(value.to_string()));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn literal_expr_from_json(value: Option<&Value>, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("literal".to_string()));
    out.insert(
        "value".to_string(),
        value.cloned().unwrap_or(Value::from(0)),
    );
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn signal_expr(name: String, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("signal".to_string()));
    out.insert("name".to_string(), Value::String(name));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn unary_expr(op: &str, operand: Value, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("unary".to_string()));
    out.insert("op".to_string(), Value::String(op.to_string()));
    out.insert("operand".to_string(), operand);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn expr_ref_expr(id: usize, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("expr_ref".to_string()));
    out.insert("id".to_string(), Value::from(id as u64));
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}

fn intern_expr(expr: Value, normalized_exprs: &mut Vec<Value>) -> Value {
    let width = expr_width(Some(&expr)).unwrap_or(1);
    let expr_ref = expr_ref_expr(normalized_exprs.len(), width);
    normalized_exprs.push(expr);
    expr_ref
}

fn expr_width(expr: Option<&Value>) -> Option<usize> {
    let obj = expr?.as_object()?;
    obj.get("width").map(|w| value_to_usize(Some(w)))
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
            expr = mux_expr(port["enable"].clone(), expr, signal_expr(target.to_string(), width), width);
        }
        let process = serde_json::json!({
            "name": format!("{target}_read"), "clocked": true, "clock": port["clock"],
            "statements": [{"target": target, "expr": expr}]
        });
        module["processes"].as_array_mut().ok_or("Missing process list")?.push(process);
    }
    Ok(())
}

fn binary_expr(op: &str, left: Value, right: Value, width: usize) -> Value {
    // Reduce signed CIRCT operations to the same fixed-width primitives for
    // every engine. No host-width cast or signed host overflow is involved.
    let sign = |v: &Value| slice_expr(v.clone(), value_to_usize(v.get("width")).saturating_sub(1), 1);
    let change_sign = |v: Value, negative: Value| {
        let minus = binary_expr("-", literal_expr(0, width), v.clone(), width);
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

fn memory_read_expr(memory: &str, addr: Value, width: usize) -> Value {
    let mut out = Map::new();
    out.insert("kind".to_string(), Value::String("memory_read".to_string()));
    out.insert("memory".to_string(), Value::String(memory.to_string()));
    out.insert("addr".to_string(), addr);
    out.insert("width".to_string(), Value::from(width as u64));
    Value::Object(out)
}
