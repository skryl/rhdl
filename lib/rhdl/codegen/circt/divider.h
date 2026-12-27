// The pinned CombToSynth lowers variable division by enumerating at most
// ten unknown input bits. For general operands, express restoring division
// as a word-level Comb circuit before handing it to that same pass. Never
// enumerate the input domain or construct simulator gates here.
class Divider {
  MlirOperation anchor;
  MlirContext ctx;
  MlirLocation loc;
  unsigned width;
  MlirValue zero;

  MlirValue create(const char *name, unsigned bits,
                   std::initializer_list<MlirValue> operands,
                   const char *attr = nullptr, unsigned parameter = 0) {
    auto state = mlirOperationStateGet(mlirStringRefCreateFromCString(name), loc);
    auto type = mlirIntegerTypeGet(ctx, bits);
    mlirOperationStateAddResults(&state, 1, &type);
    if (operands.size())
      mlirOperationStateAddOperands(&state, operands.size(), operands.begin());
    if (attr) {
      auto key = mlirIdentifierGet(ctx, mlirStringRefCreateFromCString(attr));
      auto attrType = string(attr) == "lowBit" ? mlirIntegerTypeGet(ctx, 32) : type;
      auto value = mlirNamedAttributeGet(key, mlirIntegerAttrGet(attrType, parameter));
      mlirOperationStateAddAttributes(&state, 1, &value);
    }
    auto op = mlirOperationCreate(&state);
    if (mlirOperationIsNull(op))
      throw std::runtime_error("Cannot construct Comb divider");
    mlirBlockInsertOwnedOperationBefore(mlirOperationGetBlock(anchor), anchor, op);
    return mlirOperationGetResult(op, 0);
  }

  MlirValue extract(MlirValue x, unsigned bit, unsigned length = 1) {
    return create("comb.extract", length, {x}, "lowBit", bit);
  }

  MlirValue negateIf(MlirValue sign, MlirValue x) {
    auto neg = create("comb.sub", width, {zero, x});
    return create("comb.mux", width, {sign, neg, x});
  }

public:
  explicit Divider(MlirOperation op)
      : anchor(op), ctx(mlirOperationGetContext(op)), loc(mlirOperationGetLocation(op)),
        width(mlirIntegerTypeGetWidth(mlirValueGetType(mlirOperationGetResult(op, 0)))),
        zero(create("hw.constant", width, {}, "value")) {}

  void lower(bool isSigned, bool modulo) {
    auto lhs = mlirOperationGetOperand(anchor, 0);
    auto rhs = mlirOperationGetOperand(anchor, 1);
    auto sign = extract(lhs, width - 1);
    if (isSigned) {
      auto rightSign = extract(rhs, width - 1);
      lhs = negateIf(sign, lhs);
      rhs = negateIf(rightSign, rhs);
      if (!modulo)
        sign = create("comb.xor", 1, {sign, rightSign});
    }

    // Use an extra bit for borrow. Each iteration shifts in one dividend
    // bit. A successful subtraction appends a one to the quotient.
    auto divisor = create("comb.concat", width + 1, {create("hw.constant", 1, {}, "value"), rhs});
    auto rem = zero;
    MlirValue quotient{};
    auto one = create("hw.constant", 1, {}, "value", 1);
    for (unsigned i = width; i-- > 0;) {
      auto shifted = create("comb.concat", width + 1, {rem, extract(lhs, i)});
      auto diff = create("comb.sub", width + 1, {shifted, divisor});
      auto borrow = extract(diff, width);
      rem = create("comb.mux", width, {borrow, extract(shifted, 0, width), extract(diff, 0, width)});
      if (!modulo) {
        auto bit = create("comb.xor", 1, {borrow, one});
        quotient = i == width - 1 ? bit : create("comb.concat", width - i, {quotient, bit});
      }
    }
    auto result = modulo ? rem : quotient;
    if (isSigned)
      result = negateIf(sign, result);
    // RHDL's two-state profile defines both x/0 and x%0 as zero.
    auto unit = create("hw.constant", width + 1, {}, "value", 1);
    auto minusOne = create("comb.sub", width + 1, {divisor, unit});
    result = create("comb.mux", width, {extract(minusOne, width), zero, result});
    mlirValueReplaceAllUsesOfWith(mlirOperationGetResult(anchor, 0), result);
    mlirOperationRemoveFromParent(anchor);
    mlirOperationDestroy(anchor);
  }
};

void prepareDividers(MlirOperation module) {
  if (kind(module) != "hw.module")
    return;
  auto block = mlirRegionGetFirstBlock(mlirOperationGetRegion(module, 0));
  for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);) {
    auto next = mlirOperationGetNextInBlock(op);
    auto name = kind(op);
    if (name == "comb.divu" || name == "comb.divs" ||
        name == "comb.modu" || name == "comb.mods")
      Divider(op).lower(name.back() == 's', name[5] == 'm');
    op = next;
  }
}
