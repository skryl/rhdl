use circt::Compiler;

#[test]
fn missing_compiler_returns_a_path_error() {
    let err = Compiler::new("missing-circt-opt-binary").unwrap_err();
    assert_eq!(err.kind(), std::io::ErrorKind::NotFound);
}

#[test]
fn reusable_tool_drains_large_input_and_diagnostics() {
    let compiler = Compiler::new("circt-opt").unwrap();
    let blank = " ".repeat(256 * 1024);
    let input = format!("{blank}hw.module @Pass(in %x: i32, out y: i32) {{ hw.output %x : i32 }}");
    let bytecode = compiler.compile(input.as_bytes()).unwrap();
    assert!(bytecode.starts_with(b"ML\xefR"));
    compiler.verify(&bytecode).unwrap();
    let invalid = format!("hw.module @Broken(out y: i1) {{ hw.output %missing : i1 }}{blank}");
    let err = compiler.verify(invalid.as_bytes()).unwrap_err();
    assert_eq!(err.kind(), std::io::ErrorKind::InvalidData);
    assert!(err.to_string().contains("missing"));
}
