//! Exercise a trusted native backend with the saved register plan or a
//! freshly compiled counter and the expected output at each rising edge.
use circt_runtime::{Backend, Model, Session};
use std::{env, error::Error, fs};

fn edge(session: &mut Session<'_>) -> Result<(), String> {
    for level in [0, 1] {
        session.poke("clock", level)?;
        session.tick()?;
        session.sample()?;
    }
    Ok(())
}

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = env::args_os().skip(1).peekable();
    let compile = args.next_if(|arg| arg == "--compile").is_some();
    let library = args
        .next()
        .ok_or("provide the path of a trusted IR backend")?;
    // SAFETY: supply only the IR libraries built in this workspace.
    let backend = unsafe { Backend::load(library)? };
    let bytes = match args.next() {
        Some(file) => fs::read(file)?,
        None => include_bytes!("../test/register.rhdp").to_vec(),
    };
    let model = Model::load(&bytes, None)?;
    if let Some(id) = args.next() {
        let hex: String = model
            .id()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect();
        assert_eq!(
            hex,
            id.to_string_lossy(),
            "different host and runtime model IDs"
        );
    }
    let mut session = Session::new(&model, &backend)?;
    if compile {
        session.compile()?;
    }
    session.reset()?;
    session.evaluate()?;
    assert!(session.vcd().is_none());
    assert!(session.peek("missing").is_err());
    assert!(session.poke("clock", 2).is_err());
    match model.name() {
        "Reg8" => {
            assert!(session.poke("q", 5).is_err());
            let mut last = 0;
            for value in [1, 250, 7, 255, 0] {
                session.poke("d", value)?;
                session.evaluate()?;
                assert_eq!(session.peek("q")?, last);
                edge(&mut session)?;
                assert_eq!(session.peek("q")?, value);
                last = value;
            }
        }
        "Counter" => {
            session.poke("reset", 1)?;
            edge(&mut session)?;
            assert_eq!(session.peek("count")?, 0);
            session.poke("reset", 0)?;
            if args.peek().is_none() {
                return Err("provide expected counts".into());
            }
            for count in args {
                edge(&mut session)?;
                assert_eq!(
                    session.peek("count")?,
                    count.to_string_lossy().parse::<u128>()?
                );
            }
        }
        name => return Err(format!("No test vector for {name}").into()),
    }
    let trace = session.vcd().unwrap();
    assert!(trace.contains(&format!("$scope module {} $end", model.name())));
    assert!(trace.contains("#1\n"));
    println!("Verified {} and its VCD waveform.", model.name());
    Ok(())
}
