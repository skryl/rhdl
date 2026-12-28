//! Check the exported Fiddle ABI, including lane packing and clocking, for
//! whichever evaluator is selected. This keeps the test independent of the
//! private implementation modules shared by the legacy engines.
use std::ffi::{c_char, c_int, c_void};
use std::ptr;

type ErrorOut = *mut *mut c_char;

extern "C" {
    fn sim_create(json: *const c_char, config: *const c_char, error: ErrorOut) -> *mut c_void;
    fn sim_destroy(ctx: *mut c_void);
    fn sim_exec(ctx: *mut c_void, op: c_int, arg: usize, error: ErrorOut) -> c_int;
    fn sim_poke_scalar(ctx: *mut c_void, name: *const c_char, value: u64, error: ErrorOut)
        -> c_int;
    fn sim_peek_bus(
        ctx: *mut c_void,
        name: *const c_char,
        values: *mut u64,
        capacity: usize,
        len: *mut usize,
        error: ErrorOut,
    ) -> c_int;
}

#[test]
fn clock_an_inverter_across_four_lanes() {
    let model = cr#"{
        "net_count":4, "inputs":{"d":[0],"clock":[1]}, "outputs":{"q":[3]},
        "gates":[{"type":"not","inputs":[0],"output":2}], "schedule":[0],
        "clock_inputs":[1], "dffs":[{"d":2,"q":3,"clock":1}]
    }"#;
    let no_error = ptr::null_mut();
    // SAFETY: all strings are NUL-terminated, the context lives through each
    // call, and the output storage has room for all four lanes.
    unsafe {
        let ctx = sim_create(model.as_ptr(), c"scalar:4".as_ptr(), no_error);
        assert!(!ctx.is_null());
        assert_eq!(sim_exec(ctx, 4, 0, no_error), 1); // compile
        for (input, expected) in [(0b0101, [0b1010]), (0b1100, [0b0011])] {
            assert_eq!(sim_poke_scalar(ctx, c"d".as_ptr(), input, no_error), 1);
            assert_eq!(sim_exec(ctx, 1, 0, no_error), 1); // tick
            let mut output = [0; 1];
            let mut count = 0;
            assert_eq!(
                sim_peek_bus(
                    ctx,
                    c"q".as_ptr(),
                    output.as_mut_ptr(),
                    output.len(),
                    &mut count,
                    no_error
                ),
                1
            );
            assert_eq!(count, expected.len());
            assert_eq!(output, expected);
        }
        sim_destroy(ctx);
    }
}
