//! Generate a rising-edge register or synchronous counter of the requested width.
use std::{env, error::Error, fs, num::NonZeroU16};

fn register(width: NonZeroU16) -> String {
    format!(
        "hw.module @Reg{width}(in %clock : !seq.clock, in %d : i{width}, out q : i{width}) {{
  %r = seq.compreg %d, %clock : i{width}
  hw.output %r : i{width}
}}\n"
    )
}

fn counter(width: NonZeroU16) -> String {
    format!(
        "hw.module @Counter(in %clock: !seq.clock, in %reset: i1, out count: i{width}) {{
  %zero = hw.constant 0 : i{width}
  %one = hw.constant 1 : i{width}
  %q = seq.compreg %next, %clock reset %reset, %zero : i{width}
  %next = comb.add %q, %one : i{width}
  hw.output %q : i{width}
}}\n"
    )
}

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = env::args_os().skip(1);
    let output = args
        .next()
        .ok_or("usage: circt-rs-examples OUTPUT.mlirbc [width] [register|counter]")?;
    let width = args
        .next()
        .unwrap_or_else(|| "8".into())
        .into_string()
        .map_err(|_| "invalid register width")?
        .parse::<NonZeroU16>()?;
    let kind = args.next().unwrap_or_else(|| "register".into());
    let source = match kind.to_str() {
        Some("register") => register(width),
        Some("counter") => counter(width),
        _ => return Err("expected register or counter".into()),
    };
    if args.next().is_some() {
        return Err("too many arguments".into());
    }
    let bytecode = circt::compile(source.as_bytes())?;
    fs::write(output, bytecode)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_designs_compile_to_verified_mlir() {
        let compiler = circt::Compiler::new("circt-opt").unwrap();
        for width in [1, 8, 32, 128] {
            let width = NonZeroU16::new(width).unwrap();
            for source in [register(width), counter(width)] {
                let bytecode = compiler.compile(source.as_bytes()).unwrap();
                compiler.verify(&bytecode).unwrap();
            }
        }
    }
}
