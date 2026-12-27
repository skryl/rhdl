// Eliminate the zero-delay signal forms still present after LLHD Deseq.
// All matches use SSA values, including back edges and addresses. Reject
// unsupported timing, ambiguous drivers and partial memory patterns.
class SignalResolver {
  MlirOperation anchor;
  MlirContext ctx;
  MlirLocation loc;
  string label;
  std::vector<MlirOperation> drives, probes;
  std::vector<MlirValue> drivers;

  [[noreturn]] void fail(const string &why) const {
    throw std::runtime_error(label + " at " + location(anchor) + ": " + why);
  }

  static MlirValue operand(MlirOperation op, unsigned i) {
    return mlirOperationGetOperand(op, i);
  }

  static MlirValue result(MlirOperation op) {
    return mlirOperationGetResult(op, 0);
  }

  static MlirOperation producer(MlirValue value) {
    return mlirValueIsAOpResult(value) ? mlirOpResultGetOwner(value) : MlirOperation{};
  }

  static bool is(MlirValue value, const string &name) {
    auto op = producer(value);
    return !mlirOperationIsNull(op) && kind(op) == name;
  }

  static std::vector<MlirOperation> users(MlirValue value) {
    std::vector<MlirOperation> ops;
    for (auto use = mlirValueGetFirstUse(value); !mlirOpOperandIsNull(use);
         use = mlirOpOperandGetNextUse(use))
      ops.push_back(mlirOpOperandGetOwner(use));
    return ops;
  }

  static void erase(MlirOperation op) {
    mlirOperationRemoveFromParent(op);
    mlirOperationDestroy(op);
  }

  MlirNamedAttribute attr(const char *key, MlirAttribute value) const {
    return mlirNamedAttributeGet(mlirIdentifierGet(ctx, mlirStringRefCreateFromCString(key)), value);
  }

  MlirOperation create(const char *name, MlirType type, const std::vector<MlirValue> &args,
                       std::initializer_list<MlirNamedAttribute> attrs = {}) const {
    auto state = mlirOperationStateGet(mlirStringRefCreateFromCString(name), loc);
    if (!mlirTypeIsNull(type))
      mlirOperationStateAddResults(&state, 1, &type);
    if (!args.empty())
      mlirOperationStateAddOperands(&state, args.size(), args.data());
    if (attrs.size())
      mlirOperationStateAddAttributes(&state, attrs.size(), attrs.begin());
    auto op = mlirOperationCreate(&state);
    if (mlirOperationIsNull(op))
      fail(string("failed to construct ") + name);
    mlirBlockInsertOwnedOperationBefore(mlirOperationGetBlock(anchor), anchor, op);
    return op;
  }

  static bool zeroImage(MlirValue value) {
    if (!is(value, "hw.aggregate_constant"))
      return false;
    auto fields = get(producer(value), "fields");
    if (!mlirAttributeIsAArray(fields))
      return false;
    for (intptr_t i = 0; i < mlirArrayAttrGetNumElements(fields); ++i) {
      auto word = mlirArrayAttrGetElement(fields, i);
      if (!mlirAttributeIsAInteger(word) || mlirIntegerTypeGetWidth(mlirAttributeGetType(word)) > 64 ||
          mlirIntegerAttrGetValueUInt(word) != 0)
        return false;
    }
    return true;
  }

  // Each writer has a private register in the imported LLHD. Its hold arm
  // is local, but the updated word is injected into the shared probe. Fuse
  // these writers into one FIR memory with a clock for each write port.
  void memory(MlirType type) {
    if (probes.size() != 1)
      fail("expected one shared memory probe");
    auto probe = result(probes.front());
    auto element = hwArrayTypeGetElementType(type);
    if (!mlirTypeIsAInteger(element))
      fail("expected an integer memory element");
    auto memType = seqFirMemTypeGet(ctx, hwArrayTypeGetSize(type),
                                   mlirIntegerTypeGetWidth(element), nullptr);
    auto i32 = mlirIntegerTypeGet(ctx, 32);
    auto zero = mlirIntegerAttrGet(i32, 0), one = mlirIntegerAttrGet(i32, 1);
    auto mem = result(create("seq.firmem", memType, {},
        {attr("readLatency", zero), attr("writeLatency", one),
         attr("ruw", zero), attr("wuw", one), attr("name", get(anchor, "name"))}));
    MlirValue readClock{};
    for (auto driver : drivers) {
      if (zeroImage(driver))
        continue;
      auto reg = producer(driver);
      if (!is(driver, "seq.firreg") || mlirOperationGetNumOperands(reg) != 2 ||
          !is(operand(reg, 0), "comb.mux"))
        fail("unsupported memory driver or initial image");
      auto next = producer(operand(reg, 0));
      auto enable = operand(next, 0);
      if (!mlirValueEqual(operand(next, 2), driver))
        fail("memory write does not hold the previous register");
      auto update = operand(next, 1);
      MlirOperation select{};
      if (is(update, "comb.mux")) {
        select = producer(update);
        // GHDL may guard the same write twice, the second time using
        // the inverted enable. Do not drop an independent mask.
        auto cond = operand(select, 0);
        if (mlirValueEqual(cond, enable) && mlirValueEqual(operand(select, 2), probe)) {
          update = operand(select, 1);
        } else if (mlirValueEqual(operand(select, 1), probe) && is(cond, "comb.xor")) {
          auto inv = producer(cond);
          if (mlirOperationGetNumOperands(inv) != 2 || !mlirValueEqual(operand(inv, 0), enable))
            fail("independent write mask");
          auto mask = operand(inv, 1);
          if (!is(mask, "hw.constant") || !mlirIntegerAttrGetValueUInt(get(producer(mask), "value")))
            fail("independent write mask");
          update = operand(select, 2);
        } else {
          fail("unsupported nested memory write selector");
        }
      }
      if (!is(update, "hw.array_inject") || !mlirValueEqual(operand(producer(update), 0), probe))
        fail("expected a shared array injection");
      auto inject = producer(update);
      auto clock = operand(reg, 1);
      if (!readClock.ptr)
        readClock = clock;
      int32_t sizes[] = {1, 1, 1, 1, 1, 0};
      create("seq.firmem.write_port", {}, {mem, operand(inject, 1), clock, enable, operand(inject, 2)},
             {attr("operandSegmentSizes", mlirDenseI32ArrayGet(ctx, 6, sizes))});
      // Only the self-hold use remains after removing the LLHD drives.
      if (users(driver).size() != 1)
        fail("unexpected additional register use");
      mlirValueReplaceAllUsesOfWith(driver, probe);
      for (auto op : {reg, next, select, inject}) {
        if (mlirOperationIsNull(op))
          continue;
        if (!users(result(op)).empty())
          fail("shared memory update also used outside the write path");
        erase(op);
      }
    }
    if (!readClock.ptr)
      fail("no clocked writer for shared memory");
    for (auto read : users(probe)) {
      if (kind(read) != "hw.array_get" || !mlirValueEqual(operand(read, 0), probe))
        fail("unsupported memory probe use " + kind(read));
      auto port = create("seq.firmem.read_port", element, {mem, operand(read, 1), readClock});
      mlirOperationSetLocation(port, mlirOperationGetLocation(read));
      mlirValueReplaceAllUsesOfWith(result(read), result(port));
      erase(read);
    }
  }

  // A firtool async-reset initializer lowers to a one-shot LLHD process
  // which halts with the reset predicate (sometimes also its replication).
  // It is redundant only for the same register, predicate and clear value.
  bool redundantReset(MlirOperation drive) const {
    auto enable = operand(drive, 3);
    if (!is(enable, "llhd.process") || drivers.size() != 1 || !is(drivers.front(), "seq.firreg"))
      return false;
    auto reg = producer(drivers.front());
    if (mlirOperationGetNumOperands(reg) != 4 ||
        mlirAttributeIsNull(mlirOperationGetAttributeByName(reg, mlirStringRefCreateFromCString("isAsync"))))
      return false;
    auto process = producer(enable);
    auto body = mlirRegionGetFirstBlock(mlirOperationGetRegion(process, 0));
    if (mlirBlockIsNull(body) || !mlirBlockIsNull(mlirBlockGetNextInRegion(body)))
      return false;
    auto halt = mlirBlockGetTerminator(body);
    if (mlirOperationIsNull(halt) || kind(halt) != "llhd.halt")
      return false;
    for (auto op = mlirBlockGetFirstOperation(body); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op))
      if (kind(op) != "comb.replicate" && kind(op) != "llhd.halt")
        return false;
    auto index = mlirOpResultGetResultNumber(enable);
    auto reset = operand(reg, 2), clear = operand(reg, 3);
    if (index >= mlirOperationGetNumOperands(halt) || !mlirValueEqual(operand(halt, index), reset) ||
        !is(clear, "hw.constant"))
      return false;
    auto data = operand(drive, 1);
    if (is(data, "hw.constant"))
      return mlirAttributeEqual(get(producer(data), "value"), get(producer(clear), "value"));
    if (!is(data, "llhd.process") || !mlirOperationEqual(producer(data), process))
      return false;
    index = mlirOpResultGetResultNumber(data);
    if (index >= mlirOperationGetNumOperands(halt))
      return false;
    auto replicated = operand(halt, index);
    auto type = mlirValueGetType(clear);
    return is(replicated, "comb.replicate") &&
           mlirValueEqual(operand(producer(replicated), 0), reset) && mlirTypeIsAInteger(type) &&
           mlirAttributeEqual(get(producer(clear), "value"), mlirIntegerAttrGet(type, -1));
  }

  // Only fold a one-shot process if it has no effects and its actual
  // result is constant. The drive's value and its enable are independent.
  bool constantInitializer(MlirOperation drive) {
    auto enable = operand(drive, 3);
    if (!is(enable, "llhd.process"))
      return false;
    auto block = mlirRegionGetFirstBlock(mlirOperationGetRegion(producer(enable), 0));
    if (mlirBlockIsNull(block) || !mlirBlockIsNull(mlirBlockGetNextInRegion(block)))
      return false;
    auto halt = mlirBlockGetTerminator(block);
    auto index = mlirOpResultGetResultNumber(enable);
    if (mlirOperationIsNull(halt) || kind(halt) != "llhd.halt" || index >= mlirOperationGetNumOperands(halt))
      return false;
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op))
      if (kind(op) != "hw.constant" && kind(op) != "llhd.halt")
        return false;
    auto predicate = operand(halt, index);
    if (!is(predicate, "hw.constant"))
      return false;
    auto value = get(producer(predicate), "value");
    if (mlirAttributeEqual(value, mlirIntegerAttrGet(mlirValueGetType(predicate), 0)))
      return true;
    auto data = operand(drive, 1);
    if (!is(data, "hw.constant") || drivers.size() != 1 || !is(drivers.front(), "seq.firreg"))
      return false;
    drivers.push_back(data);
    return true;
  }

  MlirValue scalar(MlirType type, bool wired) {
    if (drivers.empty())
      return operand(anchor, 0);
    if (drivers.size() == 1)
      return drivers.front();
    if (wired)
      return result(create("comb.or", type, drivers));
    if (drivers.size() == 2) {
      for (unsigned i = 0; i != 2; ++i) {
        auto reg = drivers[i], init = drivers[1-i];
        if (!is(reg, "seq.firreg") || !is(init, "hw.constant"))
          continue;
        auto key = mlirStringRefCreateFromCString("preset");
        auto prev = mlirOperationGetAttributeByName(producer(reg), key);
        auto value = get(producer(init), "value");
        if (!mlirAttributeIsNull(prev) && !mlirAttributeEqual(prev, value))
          fail("conflicting initial values");
        mlirOperationSetAttributeByName(producer(reg), key, value);
        return reg;
      }
    }
    fail("multiple drivers require explicit resolution");
  }

public:
  // Lower a forwarded probe only after its source has resolved. An
  // initializer on the forwarding signal must agree with the underlying
  // register preset, even when its declaration precedes the register.
  static bool forwardsProbe(MlirOperation sig) {
    for (auto use : users(result(sig)))
      if (kind(use) == "llhd.drv" && is(operand(use, 1), "llhd.prb"))
        return true;
    return false;
  }

  SignalResolver(MlirOperation sig, const string &module, const std::unordered_set<string> &buses)
      : anchor(sig), ctx(mlirOperationGetContext(sig)), loc(mlirOperationGetLocation(sig)) {
    auto name = mlirOperationGetAttributeByName(sig, mlirStringRefCreateFromCString("name"));
    label = module + "." + (mlirAttributeIsNull(name) ? "<unnamed>" : attribute(name));
    std::vector<MlirLocation> locations{loc};
    std::vector<MlirOperation> conditional;
    for (auto op : users(result(sig))) {
      if (kind(op) == "llhd.prb") {
        probes.push_back(op);
        continue;
      }
      if (kind(op) != "llhd.drv" || (mlirOperationGetNumOperands(op) != 3 && mlirOperationGetNumOperands(op) != 4))
        fail("unsupported driver " + kind(op));
      if (mlirOperationGetNumOperands(op) == 4)
        conditional.push_back(op);
      auto delay = operand(op, 2);
      if (!is(delay, "llhd.constant_time"))
        fail("dynamic driver delay");
      auto time = get(producer(delay), "value");
      if (!llhdAttrIsATimeAttr(time) || llhdTimeAttrGetSeconds(time) ||
          llhdTimeAttrGetDelta(time) || llhdTimeAttrGetEpsilon(time) > 1)
        fail("delayed driver");
      drives.push_back(op);
      locations.push_back(mlirOperationGetLocation(op));
    }
    loc = mlirLocationFusedGet(ctx, locations.size(), locations.data(), MlirAttribute{});
    // MLIR use lists are unordered. Preserve declaration order for writes.
    for (auto op = mlirBlockGetFirstOperation(mlirOperationGetBlock(sig));
         !mlirOperationIsNull(op); op = mlirOperationGetNextInBlock(op)) {
      if (kind(op) == "llhd.drv" && mlirOperationGetNumOperands(op) == 3 &&
          mlirValueEqual(operand(op, 0), result(sig)))
        drivers.push_back(operand(op, 1));
    }
    if (drivers.size() + conditional.size() != drives.size())
      fail("unexpected nested driver");
    for (auto op : conditional)
      if (!redundantReset(op) && !constantInitializer(op))
        fail("unsupported conditional LLHD driver (Nonconstant LLHD initial drive enable or unmatched reset)");
    for (auto op : drives)
      erase(op);
    auto type = mlirValueGetType(operand(sig, 0));
    if (hwTypeIsAArrayType(type) && drivers.size() > 1)
      memory(type);
    else {
      auto replacement = scalar(type, buses.count(label));
      for (auto op : probes)
        mlirValueReplaceAllUsesOfWith(result(op), replacement);
    }
    for (auto op : probes)
      erase(op);
    erase(sig);
  }
};

void resolveSignals(MlirOperation root, int count, char **names) {
  std::unordered_set<string> buses(names, names + count);
  for (auto mod : modules(root)) {
    if (kind(mod) != "hw.module")
      continue;
    auto block = mlirRegionGetFirstBlock(mlirOperationGetRegion(mod, 0));
    std::vector<MlirOperation> signals, times, initializers;
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op)) {
      if (kind(op) == "llhd.sig")
        signals.push_back(op);
      if (kind(op) == "llhd.drv" && mlirOperationGetNumOperands(op) == 4) {
        auto enable = mlirOperationGetOperand(op, 3);
        if (mlirValueIsAOpResult(enable)) {
          auto owner = mlirOpResultGetOwner(enable);
          if (kind(owner) == "llhd.process" &&
              std::none_of(initializers.begin(), initializers.end(),
                           [owner](MlirOperation other) { return mlirOperationEqual(owner, other); }))
            initializers.push_back(owner);
        }
      }
      if (kind(op) == "llhd.constant_time")
        times.push_back(op);
    }
    const auto symbol = attribute(get(mod, "sym_name"));
    while (!signals.empty()) {
      std::vector<MlirOperation> pending;
      for (auto sig : signals) {
        if (SignalResolver::forwardsProbe(sig))
          pending.push_back(sig);
        else
          SignalResolver(sig, symbol, buses);
      }
      if (pending.size() == signals.size())
        throw std::runtime_error(symbol + ": unresolved LLHD probe cycle at " + location(pending.front()));
      signals.swap(pending);
    }
    for (auto process : initializers) {
      for (intptr_t i = 0; i < mlirOperationGetNumResults(process); ++i)
        if (!mlirOpOperandIsNull(mlirValueGetFirstUse(mlirOperationGetResult(process, i))))
          throw std::runtime_error("LLHD initializer also drives another use at " + location(process));
      mlirOperationRemoveFromParent(process);
      mlirOperationDestroy(process);
    }
    for (auto time : times) {
      if (!mlirOpOperandIsNull(mlirValueGetFirstUse(mlirOperationGetResult(time, 0))))
        throw std::runtime_error("Unresolved LLHD timing at " + location(time));
      mlirOperationRemoveFromParent(time);
      mlirOperationDestroy(time);
    }
  }
  if (!mlirOperationVerify(root))
    throw std::runtime_error("Invalid normalized signal wiring");
  project(root, 0, names);
}
