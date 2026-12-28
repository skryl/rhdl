// Adapt the forms left by LLHD Deseq to the two-state RTL profile.
// Keep the CFG intact. CIRCT proves sensitivity, unrolls statically bounded
// loops, folds the branch arguments and turns them into muxes.
class ProcessLowering : private HostRewriter {
  MlirBlock entry{}, resume{};
  MlirOperation first{}, wait{}, gate{};
  intptr_t yields = 0;

  static MlirValue arg(MlirBlock block, intptr_t n) {
    return mlirBlockGetArgument(block, n);
  }

  static bool bit(MlirValue value, bool expected) {
    if (!is(value, "hw.constant"))
      return false;
    auto type = mlirValueGetType(value);
    return mlirTypeIsAInteger(type) && mlirIntegerTypeGetWidth(type) == 1 &&
           mlirAttributeEqual(get(producer(value), "value"), mlirIntegerAttrGet(type, expected));
  }

  static MlirValue inverted(MlirValue value) {
    if (is(value, "comb.xor") && mlirOperationGetNumOperands(producer(value)) == 2) {
      auto op = producer(value);
      for (unsigned i = 0; i < 2; ++i)
        if (bit(operand(op, 1 - i), true))
          return operand(op, i);
    }
    return {};
  }

  // Return the yield value on one incoming edge of the wait block.
  MlirValue incoming(MlirOperation branch, unsigned dest, MlirValue value) const {
    if (!mlirValueIsABlockArgument(value) ||
        !mlirBlockEqual(mlirBlockArgumentGetOwner(value), mlirOperationGetBlock(wait)))
      return value;
    intptr_t offset = kind(branch) == "cf.cond_br" ? 1 : 0;
    if (dest == 1)
      offset += mlirBlockGetNumArguments(mlirOperationGetSuccessor(branch, 0));
    return operand(branch, offset + mlirBlockArgumentGetArgNumber(value));
  }

  MlirValue from(MlirOperation branch, unsigned index, MlirValue value) const {
    return mlirOperationEqual(producer(value), anchor)
               ? incoming(branch, index, operand(wait, mlirOpResultGetResultNumber(value)))
               : value;
  }

  void redirect(MlirBlock target, const std::vector<MlirValue> &args) const {
    auto state = mlirOperationStateGet(stringRef("cf.br"), mlirOperationGetLocation(first));
    mlirOperationStateAddSuccessors(&state, 1, &target);
    if (!args.empty())
      mlirOperationStateAddOperands(&state, args.size(), args.data());
    mlirBlockInsertOwnedOperationBefore(entry, first, mlirOperationCreate(&state));
    erase(first);
  }

  // Move this region to an llhd.combinational and preserve every result
  // and source location, replacing only the wait/halt terminator.
  void combinational(MlirOperation exit) const {
    auto yield = mlirOperationStateGet(stringRef("llhd.yield"), mlirOperationGetLocation(exit));
    for (intptr_t i = 0; i < yields; ++i) {
      auto value = operand(exit, i);
      mlirOperationStateAddOperands(&yield, 1, &value);
    }
    mlirBlockInsertOwnedOperationBefore(mlirOperationGetBlock(exit), exit, mlirOperationCreate(&yield));
    erase(exit);
    auto region = mlirRegionCreate();
    mlirRegionTakeBody(region, mlirOperationGetRegion(anchor, 0));
    auto state = mlirOperationStateGet(stringRef("llhd.combinational"), loc);
    mlirOperationStateAddOwnedRegions(&state, 1, &region);
    for (intptr_t i = 0; i < yields; ++i) {
      auto type = mlirValueGetType(mlirOperationGetResult(anchor, i));
      mlirOperationStateAddResults(&state, 1, &type);
    }
    auto op = mlirOperationCreate(&state);
    mlirBlockInsertOwnedOperationBefore(mlirOperationGetBlock(anchor), anchor, op);
    for (intptr_t i = 0; i < yields; ++i)
      mlirValueReplaceAllUsesOfWith(mlirOperationGetResult(anchor, i), mlirOperationGetResult(op, i));
    erase(anchor);
  }

  struct Edge {
    MlirValue signal;
    bool rising;
  };

  // A transition is (!past & now) or (past & !now). Match SSA identities
  // rather than port names or the order of the two sensitivity lists.
  Edge matchEdge(MlirValue test, intptr_t count, std::vector<MlirValue> &past) const {
    if (is(test, "comb.and") && mlirOperationGetNumOperands(producer(test)) == 2) {
      for (intptr_t i = 0; i < count; ++i) {
        auto prev = arg(resume, i);
        auto now = operand(wait, yields + count + i);
        for (unsigned j = 0; j < 2; ++j) {
          auto a = operand(producer(test), j), b = operand(producer(test), 1-j);
          bool rising = mlirValueEqual(inverted(a), prev) && mlirValueEqual(b, now);
          bool falling = mlirValueEqual(a, prev) && mlirValueEqual(inverted(b), now);
          if (!rising && !falling)
            continue;
          if (!mlirValueIsNull(past[i]))
            fail("duplicate edge trigger");
          past[i] = constant(!rising);
          return {now, rising};
        }
      }
    }
    fail("unsupported LLHD edge predicate");
  }

  MlirValue constant(bool value) const {
    auto i1 = mlirIntegerTypeGet(ctx, 1);
    return result(create("hw.constant", i1, {}, {attr("value", mlirIntegerAttrGet(i1, value))}));
  }

  MlirValue active(Edge edge) const {
    if (edge.rising)
      return edge.signal;
    return result(create("comb.xor", mlirValueGetType(edge.signal), {edge.signal, constant(true)}));
  }

  static bool asserted(Edge edge, MlirValue predicate) {
    return mlirValueEqual(edge.signal, edge.rising ? predicate : inverted(predicate));
  }

  // Reset on a subset of writes is common in FIFOs. The reset arm must
  // return directly to the wait and either hold or write a literal value.
  // A one-bit reset mux may have been canonicalized into a single AND.
  bool resetArm(Edge edge, MlirOperation branch, const std::vector<MlirOperation> &drives,
                std::vector<MlirValue> &clears) const {
    if (kind(branch) == "cf.cond_br") {
      if (!asserted(edge, operand(branch, 0)) ||
          !mlirBlockEqual(mlirOperationGetSuccessor(branch, 0), mlirOperationGetBlock(wait)))
        return false;
      for (auto drive : drives) {
        auto enable = from(branch, 0, operand(drive, 3));
        auto data = from(branch, 0, operand(drive, 1));
        if (bit(enable, false))
          clears.push_back({});
        else if (bit(enable, true) && is(data, "hw.constant"))
          clears.push_back(data);
        else
          return false;
      }
    } else if (kind(branch) == "cf.br" &&
               mlirBlockEqual(mlirOperationGetSuccessor(branch, 0), mlirOperationGetBlock(wait))) {
      for (auto drive : drives) {
        auto data = from(branch, 0, operand(drive, 1));
        if (!bit(from(branch, 0, operand(drive, 3)), true) || !is(data, "comb.and"))
          return false;
        bool found = false;
        for (intptr_t i = 0; i < mlirOperationGetNumOperands(producer(data)); ++i)
          found |= asserted({edge.signal, !edge.rising}, operand(producer(data), i));
        if (!found)
          return false;
        clears.push_back(constant(false));
      }
    } else {
      return false;
    }
    return true;
  }

  void registers(const std::vector<MlirOperation> &drives, intptr_t count) {
    gate = mlirBlockGetTerminator(resume);
    if (count > 2 || kind(gate) != "cf.cond_br" ||
        !mlirBlockEqual(mlirOperationGetSuccessor(gate, 1), mlirOperationGetBlock(wait)))
      fail("unsupported LLHD trigger control flow");
    for (auto drive : drives)
      if (!bit(from(gate, 1, operand(drive, 3)), false))
        fail("drive without a matching clock edge");
    std::vector<MlirValue> past(count), clears(drives.size());
    auto test = operand(gate, 0);
    if (count == 2 && (!is(test, "comb.or") || mlirOperationGetNumOperands(producer(test)) != 2))
      fail("unsupported clock/reset condition");
    Edge clock = matchEdge(count == 1 ? test : operand(producer(test), 0), count, past);
    MlirValue reset{};
    if (count == 2) {
      auto other = matchEdge(operand(producer(test), 1), count, past);
      auto branch = mlirBlockGetTerminator(mlirOperationGetSuccessor(gate, 0));
      clears.clear();
      if (!resetArm(other, branch, drives, clears)) {
        clears.clear();
        if (!resetArm(clock, branch, drives, clears))
          fail("unrecognized asynchronous reset arm");
        std::swap(clock, other);
      }
      reset = active(other);
    }
    auto clk = result(create("seq.to_clock", seqClockTypeGet(ctx), {clock.signal}));
    if (!clock.rising)
      clk = result(create("seq.clock_inv", seqClockTypeGet(ctx), {clk}));

    // The register owns the edge. Evaluate the original clocked body once
    // per transition; remaining nested enables stay in its data path.
    redirect(resume, past);
    mlirOperationSetOperand(gate, 0, constant(true));
    auto delay = result(create("llhd.constant_time", llhdTimeTypeGet(ctx), {},
                       {attr("value", llhdTimeAttrGet(ctx, stringRef("ns"), 0, 0, 1))}));
    for (size_t i = 0; i < drives.size(); ++i) {
      auto drive = drives[i];
      auto signal = operand(drive, 0), data = operand(drive, 1), enable = operand(drive, 3);
      auto type = mlirValueGetType(data);
      auto id = mlirOperationGetAttributeByName(producer(signal), stringRef("name"));
      auto name = attr("name", mlirAttributeIsNull(id) ? mlirStringAttrGet(ctx, stringRef("")) : id);
      auto reg = mlirValueIsNull(clears[i])
          ? create("seq.firreg", type, {data, clk}, {name})
          : create("seq.firreg", type, {data, clk, reset, clears[i]},
                   {name, attr("isAsync", mlirUnitAttrGet(ctx))});
      Initializers::preset(producer(signal), reg);
      auto next = result(create("comb.mux", type, {enable, data, result(reg)}));
      mlirOperationSetOperand(reg, 0, next);
      MlirValue args[] = {signal, result(reg), delay};
      mlirOperationSetOperands(drive, 3, args);
    }
    combinational(wait);
  }

  // A single sensitivity bit with an unconditional direct input sample
  // models a dual-edge flip-flop. A wire would also change between events.
  bool dualEdge(const std::vector<MlirOperation> &drives) const {
    if (drives.size() != 1 || mlirOperationGetNumOperands(wait) != yields + 1)
      return false;
    auto branch = mlirBlockGetTerminator(resume);
    if (kind(branch) != "cf.br" || !mlirBlockEqual(mlirOperationGetSuccessor(branch, 0), mlirOperationGetBlock(wait)))
      return false;
    auto drive = drives.front();
    auto now = operand(wait, yields), data = from(branch, 0, operand(drive, 1));
    auto type = mlirValueGetType(now);
    if (!mlirTypeIsAInteger(type) || mlirIntegerTypeGetWidth(type) != 1 ||
        !mlirValueIsABlockArgument(data) || !mlirBlockEqual(mlirBlockArgumentGetOwner(data), mlirOperationGetBlock(anchor)) ||
        mlirValueEqual(data, now) || !bit(from(branch, 0, operand(drive, 3)), true))
      return false;
    auto clk = result(create("seq.to_clock", seqClockTypeGet(ctx), {now}));
    auto inv = result(create("seq.clock_inv", seqClockTypeGet(ctx), {clk}));
    auto unnamed = attr("name", mlirStringAttrGet(ctx, stringRef("")));
    auto t = mlirValueGetType(data);
    auto rise = result(create("seq.firreg", t, {data, clk}, {unnamed}));
    auto fall = result(create("seq.firreg", t, {data, inv}, {unnamed}));
    auto sig = producer(operand(drive, 0));
    Initializers::preset(sig, producer(rise));
    Initializers::preset(sig, producer(fall));
    auto sample = result(create("comb.mux", t, {now, rise, fall}));
    MlirValue args[] = {operand(drive, 0), sample, operand(drive, 2)};
    mlirOperationSetOperands(drive, 3, args);
    erase(anchor);
    return true;
  }

  // A procedural slice assignment reads the untouched bits from the bus
  // it is building. Include those self-probes in the dependency check.
  // Other unobserved inputs still require diagnostics from LowerProcesses.
  void observePartialWrites(const std::vector<MlirOperation> &drives) const {
    std::vector<MlirValue> values;
    for (intptr_t i = 0; i < mlirOperationGetNumOperands(wait); ++i)
      values.push_back(operand(wait, i));
    for (auto drive : drives) {
      for (auto use : users(operand(drive, 0))) {
        if (kind(use) != "llhd.prb")
          continue;
        auto probe = result(use);
        auto uses = users(probe);
        if (std::none_of(uses.begin(), uses.end(), [&](MlirOperation op) {
              return mlirOperationEqual(mlirOperationGetParentOperation(op), anchor);
            }))
          continue;
        if (std::none_of(values.begin() + yields, values.end(), [&](MlirValue v) { return mlirValueEqual(v, probe); }))
          values.push_back(probe);
      }
    }
    if (values.size() == static_cast<size_t>(mlirOperationGetNumOperands(wait)))
      return;
    int32_t sizes[] = {static_cast<int32_t>(yields), 0, static_cast<int32_t>(values.size() - yields), 0};
    mlirOperationSetOperands(wait, values.size(), values.data());
    mlirOperationSetAttributeByName(wait, stringRef("operandSegmentSizes"), mlirDenseI32ArrayGet(ctx, 4, sizes));
  }

  // A narrow unsigned for-loop index is often zero-extended to the width
  // of an unsized Verilog limit. LLHD's unroller requires the block argument
  // itself on the left. Drop only leading zeroes and a lossless bound cast.
  void narrowLoopBound(MlirOperation cmp) const {
    constexpr int ult = 6; // comb::ICmpPredicate
    auto lhs = operand(cmp, 0), rhs = operand(cmp, 1);
    if (mlirIntegerAttrGetValueInt(get(cmp, "predicate")) != ult ||
        !is(lhs, "comb.concat") || !is(rhs, "hw.constant") ||
        mlirIntegerTypeGetWidth(mlirValueGetType(rhs)) > 64)
      return;
    auto concat = producer(lhs);
    if (mlirOperationGetNumOperands(concat) != 2)
      return;
    auto pad = operand(concat, 0), index = operand(concat, 1);
    if (!is(pad, "hw.constant") || mlirIntegerAttrGetValueUInt(get(producer(pad), "value")) != 0 ||
        !mlirValueIsABlockArgument(index) ||
        !mlirBlockEqual(mlirBlockArgumentGetOwner(index), mlirOperationGetBlock(cmp)))
      return;
    auto type = mlirValueGetType(index);
    auto bound = mlirIntegerAttrGetValueUInt(get(producer(rhs), "value"));
    if (bound >> mlirIntegerTypeGetWidth(type))
      return;
    auto limit = create("hw.constant", type, {}, {attr("value", mlirIntegerAttrGet(type, bound))});
    mlirOperationSetOperand(cmp, 0, index);
    mlirOperationSetOperand(cmp, 1, result(limit));
  }

  // A multi-block initial region may read back its own signal during a
  // bit-by-bit initialization. It runs exactly once against the initial
  // image. Never substitute the live register or sample an external input.
  void initializer(MlirOperation halt, const std::vector<MlirOperation> &drives) {
    std::unordered_set<const void *> targets;
    for (auto drive : drives)
      targets.insert(operand(drive, 0).ptr);
    for (auto block = entry; !mlirBlockIsNull(block); block = mlirBlockGetNextInRegion(block)) {
      for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
           op = mlirOperationGetNextInBlock(op)) {
        for (intptr_t i = 0; i < mlirOperationGetNumOperands(op); ++i) {
          auto v = operand(op, i);
          auto owner = mlirValueIsABlockArgument(v) ? mlirBlockArgumentGetOwner(v)
                                                    : mlirOperationGetBlock(producer(v));
          if (mlirOperationEqual(mlirBlockGetParentOperation(owner), anchor) || is(v, "hw.constant"))
            continue;
          if (is(v, "llhd.prb")) {
            auto sig = operand(producer(v), 0);
            if (targets.count(sig.ptr) && is(operand(producer(sig), 0), "hw.constant")) {
              mlirOperationSetOperand(op, i, operand(producer(sig), 0));
              continue;
            }
          }
          fail("nonconstant LLHD initial value");
        }
        // Unsigned i != all-ones is equivalent to i < all-ones, a loop
        // bound recognized by the pinned LLHD unroller.
        if (kind(op) == "comb.icmp" && is(operand(op, 1), "hw.constant")) {
          auto bound = operand(op, 1);
          auto predicate = get(op, "predicate");
          constexpr int ne = 1, ult = 6; // Comb ICmpPredicate
          if (mlirIntegerAttrGetValueInt(predicate) == ne &&
              mlirAttributeEqual(get(producer(bound), "value"), mlirIntegerAttrGet(mlirValueGetType(bound), -1)))
            mlirOperationSetAttributeByName(op, stringRef("predicate"),
                mlirIntegerAttrGet(mlirAttributeGetType(predicate), ult));
        }
      }
    }
    combinational(halt);
  }

public:
  ProcessLowering(MlirOperation process, const string &module) : HostRewriter(process) {
    label = module + " LLHD process";
    const bool region = kind(process) == "llhd.combinational";
    entry = mlirRegionGetFirstBlock(mlirOperationGetRegion(anchor, 0));
    first = mlirBlockGetTerminator(entry);
    if (kind(first) == "llhd.halt")
      return; // SignalResolver verifies single-block reset/initial values.
    MlirOperation halt{};
    for (auto b = entry; !mlirBlockIsNull(b); b = mlirBlockGetNextInRegion(b)) {
      for (auto op = mlirBlockGetFirstOperation(b); !mlirOperationIsNull(op); op = mlirOperationGetNextInBlock(op)) {
        auto k = kind(op);
        if (k == "comb.icmp")
          narrowLoopBound(op);
        if (region)
          continue;
        if (k == "llhd.wait" || k == "llhd.halt") {
          if (!mlirOperationIsNull(wait) || !mlirOperationIsNull(halt))
            fail("multiple waits or exits");
          (k == "llhd.wait" ? wait : halt) = op;
        } else if (k != "cf.br" && k != "cf.cond_br" && k.rfind("comb.", 0) != 0 &&
                   k.rfind("hw.array_", 0) != 0 && k != "hw.bitcast" && k != "hw.constant") {
          fail("unsupported operation " + k);
        }
      }
    }
    if (region)
      return;
    std::vector<MlirOperation> drives;
    std::unordered_set<const void *> seen;
    yields = mlirOperationGetNumResults(anchor);
    for (intptr_t i = 0; i < yields; ++i) {
      for (auto op : users(mlirOperationGetResult(anchor, i))) {
        if (!seen.insert(op.ptr).second)
          continue;
        if (kind(op) != "llhd.drv" || mlirOperationGetNumOperands(op) != 4 ||
            !is(operand(op, 0), "llhd.sig") || !is(operand(op, 2), "llhd.constant_time"))
          fail("expected conditional signal drives");
        auto time = get(producer(operand(op, 2)), "value");
        if (llhdTimeAttrGetSeconds(time) || llhdTimeAttrGetDelta(time) + llhdTimeAttrGetEpsilon(time) > 1)
          fail("delayed driver");
        drives.push_back(op);
      }
    }
    if (!mlirOperationIsNull(halt)) {
      initializer(halt, drives);
      return;
    }
    if (mlirOperationIsNull(wait) || kind(first) != "cf.br" ||
        !mlirBlockEqual(mlirOperationGetSuccessor(first, 0), mlirOperationGetBlock(wait)))
      fail("expected a single initial wait");
    auto sizes = get(wait, "operandSegmentSizes");
    if (!mlirAttributeIsADenseI32Array(sizes) || mlirDenseArrayGetNumElements(sizes) != 4 ||
        mlirDenseI32ArrayGetElement(sizes, 0) != yields || mlirDenseI32ArrayGetElement(sizes, 1) != 0)
      fail("timed or malformed wait");
    for (auto drive : drives)
      if (!bit(from(first, 0, operand(drive, 3)), false))
        fail("initial drive before wait");
    resume = mlirOperationGetSuccessor(wait, 0);
    auto count = mlirBlockGetNumArguments(resume);
    if (!count) {
      if (dualEdge(drives))
        return;
      observePartialWrites(drives);
      // Begin at the first observed event. LLHD LowerProcesses will
      // independently reject an incomplete sensitivity list.
      redirect(resume, {});
      return;
    }
    if (mlirDenseI32ArrayGetElement(sizes, 2) != count)
      fail("incomplete trigger list");
    for (intptr_t i = 0; i < count; ++i) {
      auto signal = operand(wait, yields + count + i);
      bool found = false;
      for (intptr_t j = 0; j < count; ++j)
        found |= mlirValueEqual(signal, operand(wait, yields + j));
      if (!found)
        fail("unobserved edge input");
    }
    registers(drives, count);
  }
};

void lowerProcesses(MlirOperation root) {
  for (auto module : modules(root)) {
    if (kind(module) != "hw.module")
      continue;
    auto block = mlirRegionGetFirstBlock(mlirOperationGetRegion(module, 0));
    auto symbol = attribute(get(module, "sym_name"));
    std::vector<MlirOperation> processes;
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op))
      if (kind(op) == "llhd.process" || kind(op) == "llhd.combinational")
        processes.push_back(op);
    for (auto process : processes)
      ProcessLowering(process, symbol);
  }
  if (!mlirOperationVerify(root))
    throw std::runtime_error("Invalid LLHD process specialization");
  project(root, 0, nullptr);
}
