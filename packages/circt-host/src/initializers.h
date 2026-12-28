// Preserve scalar Verilog startup values until CIRCT infers registers.
// A one-shot blocking assignment and a declaration initializer both set the
// initial value of a signal. Neither is a second, permanent driver.
class Initializers : private HostRewriter {
  static constexpr const char *initial = "rhdl.initial";
  bool initialized = false;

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
    // Blocking assignments in one procedure have a defined order.
    // Concurrent initial procedures must agree on each target.
    std::unordered_set<const void *> assigned;
    for (auto it = writes.rbegin(); it != writes.rend(); ++it) {
      auto op = *it;
      auto var = producer(operand(op, 0));
      if (!assigned.insert(var.ptr).second)
        continue;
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
          is(operand(op, 0), "moore.constant")) {
        initialized = true;
        mlirOperationSetLocation(op, mlirLocationNameGet(ctx, stringRef(initial), mlirOperationGetLocation(op)));
      }
    }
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
    bool deferred = false;
    for (auto op : users(result(sig))) {
      if (kind(op) == "llhd.drv" && mlirOperationGetNumOperands(op) == 4)
        deferred = true;
      if (kind(op) != "llhd.drv" || !mlirValueEqual(operand(op, 0), result(sig)) ||
          !is(operand(op, 1), "seq.firreg"))
        continue;
      preset(sig, producer(operand(op, 1)));
    }
    // Conditional event controls can still become registers when the
    // remaining LLHD processes are specialized, including dual-edge inputs.
    if (!deferred)
      mlirOperationRemoveAttributeByName(sig, stringRef(initial));
  }

  void signals(void (Initializers::*visit)(MlirOperation)) {
    for (auto mod : modules(anchor)) {
      if (kind(mod) != "hw.module")
        continue;
      for (auto op = mlirBlockGetFirstOperation(body(mod)); !mlirOperationIsNull(op);
           op = mlirOperationGetNextInBlock(op))
        if (kind(op) == "llhd.sig")
          (this->*visit)(op);
    }
    if (!mlirOperationVerify(anchor))
      fail("invalid LLHD module");
    writeBytecode(anchor);
  }

public:
  explicit Initializers(MlirOperation root) : HostRewriter(root) {
    label = "Verilog initialization";
  }

  void materialize() {
    for (auto op = mlirBlockGetFirstOperation(body(anchor)); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op))
      if (kind(op) == "moore.module")
        prepare(op);
    // An empty response keeps the original Moore input on the normal
    // circt-verilog path, without serializing and reloading the LLHD.
    if (!initialized)
      return;
    runPasses(anchor, {mlirCreateCIRCTConversionConvertMooreToCore(),
                       mlirCreateTransformsCSEPass(), mlirCreateTransformsCanonicalizerPass()},
              "Moore to LLHD conversion failed");
    signals(&Initializers::mark);
  }

  static void preset(MlirOperation sig, MlirOperation reg) {
    auto value = mlirOperationGetAttributeByName(sig, stringRef(initial));
    if (mlirAttributeIsNull(value))
      return;
    auto previous = mlirOperationGetAttributeByName(reg, stringRef("preset"));
    if (!mlirAttributeIsNull(previous) && !mlirAttributeEqual(previous, value))
      throw std::runtime_error("Conflicting register preset at " + location(reg));
    mlirOperationSetAttributeByName(reg, stringRef("preset"), value);
  }

  void attachPresets() { signals(&Initializers::attach); }
};
