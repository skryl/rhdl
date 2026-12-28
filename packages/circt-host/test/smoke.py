"""Exercise the pinned tool, the typed reader and the separate pass process."""
import io
import struct
import subprocess
import sys

opt, reader, importer = sys.argv[1:]
register = b"""
hw.module @Register(in %clock: !seq.clock, in %d: i8, out q: i8) {
  %r = seq.compreg %d, %clock : i8 loc("dff"("register.sv":12:6))
  hw.output %r : i8
}
hw.module @Unused(in %x: i1, out y: i1) { hw.output %x : i1 }
"""
choice = b"""
func.func @choose(%pred: i1, %a: i8, %b: i8) -> i8 {
  %r = scf.if %pred -> (i8) {
    scf.yield %a : i8
  } else {
    scf.yield %b : i8
  }
  return %r : i8
}
"""


def run(data, *args):
    return subprocess.run(args, input=data, stdout=subprocess.PIPE, check=True).stdout


def compile_mlir(source):
    return run(source, opt, "--mlir-disable-threading", "--emit-bytecode")


def expect(actual, expected):
    if actual != expected:
        raise AssertionError(f"expected {expected!r}, got {actual!r}")


def check_view(data):
    # Decode only the RHDL-CAPI-4 records used by this hardware fixture.
    stream = io.BytesIO(data)

    def uint():
        return struct.unpack("<I", stream.read(4))[0]

    def text():
        return stream.read(uint()).decode()

    def items(item):
        return [item() for _ in range(uint())]

    def attribute():
        key, tag = text(), uint()
        decode = (text, lambda: items(text), lambda: items(uint),
                  lambda: items(lambda: (text(), uint(), text())))
        return key, decode[tag]()

    def operation():
        name, _location = text(), text()
        spans = items(lambda: (text(), text(), uint(), uint(), uint(), uint()))
        items(attribute)
        operands = items(uint)
        results = items(lambda: (uint(), text(), uint(), uint(), uint(), uint()))
        expect(uint(), 0)  # regions
        return name, spans, operands, results

    expect(text(), "RHDL-CAPI-4")
    expect(uint(), 1)
    expect(text(), "hw.module")
    text()  # location
    expect(dict(items(attribute))["sym_name"], "Register")
    expect(items(lambda: (text(), text(), uint())),
           [("clock", "!seq.clock", 1), ("d", "i8", 8)])
    expect(items(lambda: (text(), text(), uint())), [("q", "i8", 8)])
    reg, output = items(operation)
    expect(reg[0], "seq.compreg")
    expect(reg[1][0][:4], ("register.sv", "dff", 12, 6))
    expect(reg[2:], ([1, 0], [(2, "i8", 8, 0, 0, 0)]))
    expect(output[0], "hw.output")
    expect(output[2:], ([2], []))
    expect(stream.read(1), b"")


projected = run(compile_mlir(register), reader, "project", "Register")
check_view(run(compile_mlir(projected), reader, "inspect"))
program = compile_mlir(choice)
unsupported = subprocess.run([reader, "lower-scf"], input=program, stderr=subprocess.PIPE)
expect(unsupported.returncode, 1)
expect(unsupported.stderr.strip(), b"Unknown CIRCT host operation")
lowered = run(program, importer, "lower-scf")
expect(lowered[:4], b"ML\xefR")
assembly = run(lowered, opt)
if b"cf.cond_br" not in assembly or b"scf.if" in assembly:
    raise AssertionError(f"SCF conversion failed: {assembly!r}")
