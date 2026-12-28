//! The interpreter and JIT must make the same scalar scheduling decision.
use super::CoreSimulator;
use serde_json::json;

pub(super) fn check_wide_probes(active: impl Fn(&CoreSimulator) -> bool) {
    let mut module = json!({
        "name":"tie_off",
        "ports":[{"name":"clk","direction":"in","width":1},
                 {"name":"d","direction":"in","width":8},
                 {"name":"y","direction":"out","width":8}],
        "nets":[{"name":"tie","width":129}],
        "assigns":[
            {"target":"tie","expr":{"kind":"expr_ref","id":0,"width":129}},
            {"target":"y","expr":{"kind":"signal","name":"d","width":8}}
        ],
        "exprs":[{"kind":"literal","value":"340282366920938463481821351505477763075","width":129}]
    });
    let payload = |unit: &serde_json::Value| {
        json!({"circt_json_version":1,"modules":[unit]}).to_string()
    };
    let mut sim = CoreSimulator::new(&payload(&module)).unwrap();
    assert!(active(&sim));
    for input in [0, 255, 17] {
        sim.poke("d", input).unwrap();
        sim.poke_word_by_name("tie", 2, 0).unwrap();
        sim.evaluate();
        assert_eq!(sim.peek("y").unwrap(), input);
        for (word, expected) in [3, 1, 1].into_iter().enumerate() {
            assert_eq!(sim.peek_word_by_name("tie", word).unwrap(), expected);
        }
    }

    sim.reset();
    sim.evaluate();
    assert_eq!(sim.peek_word_by_name("tie", 2).unwrap(), 1);

    // A truncated use is still a dependency on a wide net. Put the
    // reader first in the input and check the normal topological schedule.
    let mut ordered = module.clone();
    ordered["assigns"][1]["expr"] = json!({
        "kind":"resize","width":8,
        "expr":{"kind":"signal","name":"tie","width":129}
    });
    ordered["assigns"].as_array_mut().unwrap().swap(0, 1);
    let mut sim = CoreSimulator::new(&payload(&ordered)).unwrap();
    assert!(!active(&sim));
    sim.poke("tie", 42).unwrap();
    assert_eq!(sim.peek("tie").unwrap(), 42);
    sim.evaluate();
    assert_eq!(sim.peek("tie").unwrap(), 3);
    assert_eq!(sim.peek("y").unwrap(), 3);

    // Reading the high bit requires a real multiword evaluation.
    module["assigns"][1]["expr"] = json!({
        "kind":"slice","width":1,"low":128,"high":128,
        "base":{"kind":"signal","name":"tie","width":129}
    });
    let mut sim = CoreSimulator::new(&payload(&module)).unwrap();
    assert!(!active(&sim));
    sim.evaluate();
    assert_eq!(sim.peek("y").unwrap(), 1);
}
