// Preserve scalar Verilog startup values until CIRCT infers registers.
// A one-shot blocking assignment and a declaration initializer both set the
// initial value of a signal. Neither is a second, permanent driver.
class Initializers : private HostRewriter {
  static constexpr const char *initial = "rhdl.initial";
  static MlirBlock body(MlirOperation op) {
    return mlirRegionGetFirstBlock(mlirOperationGetRegion(op, 0));
  }

  // Only absorb a whole, untimed block of direct constant assignments.
  // Leave control flow, delays, part selects and memory writes to CIRCT.
  void collect(MlirOperation proc) {
    if (mlirIntegerAttrGetValueUInt(get(proc, "kind")) != 0) // Moore Initial
      return;
    auto block = body(proc);
    if (mlirBlockIsNull(block) || !mlirBlockIsNull(mlirBlockGetNextInRegion(block)))
      return;
    std::vector<MlirOperation> writes;
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op)) {
      if (kind(op) == "moore.return")
        continue;
      if (kind(op) != "moore.blocking_assign" || !is(operand(op, 0), "moore.variable") ||
          !is(operand(op, 1), "moore.constant"))
        return;
      writes.push_back(op);
    }
    for (auto op : writes) {
      auto var = producer(operand(op, 0));
      auto value = operand(op, 1);
      if (mlirOperationGetNumOperands(var) && !mlirValueEqual(operand(var, 0), value))
        throw std::runtime_error("Conflicting Verilog initial values at " + location(op));
      mlirOperationSetOperands(var, 1, &value);
    }
    erase(proc);
  }

  // MooreToCore also emits a zero for uninitialized variables. Mark only
  // explicit values during conversion, then immediately restore the original
  // source location. No SSA spelling, source name or literal text is parsed.
  void prepare(MlirOperation mod) {
    auto block = body(mod);
    if (mlirBlockIsNull(block))
      return;
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);) {
      auto next = mlirOperationGetNextInBlock(op);
      if (kind(op) == "moore.procedure")
        collect(op);
      op = next;
    }
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op)) {
      if (kind(op) == "moore.variable" && mlirOperationGetNumOperands(op) == 1 &&
          is(operand(op, 0), "moore.constant"))
        mlirOperationSetLocation(op, mlirLocationNameGet(ctx, stringRef(initial), mlirOperationGetLocation(op)));
    }
  }

  void lower() {
    for (auto op = mlirBlockGetFirstOperation(body(anchor)); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op))
      if (kind(op) == "moore.module")
        prepare(op);
    auto pm = mlirPassManagerCreate(ctx);
    mlirPassManagerAddOwnedPass(pm, mlirCreateCIRCTConversionConvertMooreToCore());
    mlirPassManagerAddOwnedPass(pm, mlirCreateTransformsCSEPass());
    mlirPassManagerAddOwnedPass(pm, mlirCreateTransformsCanonicalizerPass());
    mlirPassManagerAddOwnedPass(pm, mlirCreateConversionSCFToControlFlowPass());
    auto status = mlirPassManagerRunOnOp(pm, anchor);
    mlirPassManagerDestroy(pm);
    if (mlirLogicalResultIsFailure(status))
      fail("Moore to LLHD conversion failed");
  }

  void mark(MlirOperation sig) {
    auto origin = mlirOperationGetLocation(sig);
    if (!mlirLocationIsAName(origin) ||
        str(mlirIdentifierStr(mlirLocationNameGetName(origin))) != initial)
      return;
    mlirOperationSetLocation(sig, mlirLocationNameGetChildLoc(origin));
    auto data = operand(sig, 0);
    if (!is(data, "hw.constant"))
      throw std::runtime_error("Non-integer Verilog initializer at " + location(sig));
    mlirOperationSetAttributeByName(sig, stringRef(initial), get(producer(data), "value"));
  }

  // At this point Deseq has connected the new firreg directly to its
  // signal. Attach the preset before folding a permanent reset, promoting
  // probes, or combining single-bit drivers can erase this relationship.
  void attach(MlirOperation sig) {
    auto value = mlirOperationGetAttributeByName(sig, stringRef(initial));
    if (mlirAttributeIsNull(value))
      return;
    mlirOperationRemoveAttributeByName(sig, stringRef(initial));
    for (auto op : users(result(sig))) {
      if (kind(op) != "llhd.drv" || !mlirValueEqual(operand(op, 0), result(sig)) ||
          !is(operand(op, 1), "seq.firreg"))
        continue;
      auto reg = producer(operand(op, 1));
      mlirOperationSetAttributeByName(reg, stringRef("preset"), value);
    }
  }

public:
  Initializers(MlirOperation root, bool inferred) : HostRewriter(root) {
    label = "Verilog initialization";
    if (!inferred)
      lower();
    for (auto mod : modules(root)) {
      if (kind(mod) != "hw.module")
        continue;
      for (auto op = mlirBlockGetFirstOperation(body(mod)); !mlirOperationIsNull(op);
           op = mlirOperationGetNextInBlock(op)) {
        if (kind(op) == "llhd.sig")
          inferred ? attach(op) : mark(op);
      }
    }
    if (!mlirOperationVerify(root))
      fail("invalid LLHD module");
    mlirOperationWriteBytecode(root, [](MlirStringRef chunk, void *) {
      std::cout.write(chunk.data, chunk.length);
    }, nullptr);
  }
};
