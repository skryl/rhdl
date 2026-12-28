// ARC lowers presets through hw.constant, which requires integer storage.
// Change the internal register type on the backend's private module. Cloning
// preserves its symbol, name, source location, reset kind and preset bits.
class ArcPreset : private HostRewriter {
  explicit ArcPreset(MlirOperation reg) : HostRewriter(reg) {
    label = "Arcilator register preset";
  }

  void pack() {
    auto array = mlirValueGetType(result(anchor));
    auto width = hwGetBitWidth(array);
    if (width <= 0 || width > UINT32_MAX)
      fail("expected packed storage with a known width");
    auto word = mlirIntegerTypeGet(ctx, width);
    auto count = mlirOperationGetNumOperands(anchor);
    if (count != 2 && count != 4)
      fail("unexpected seq.firreg operands");

    auto data = result(create("hw.bitcast", word, {operand(anchor, 0)}));
    auto reg = mlirOperationClone(anchor);
    mlirOperationSetOperand(reg, 0, data);
    if (count == 4) {
      auto reset = result(create("hw.bitcast", word, {operand(anchor, 3)}));
      mlirOperationSetOperand(reg, 3, reset);
    }
    mlirValueSetType(result(reg), word);
    mlirBlockInsertOwnedOperationBefore(mlirOperationGetBlock(anchor), anchor, reg);
    auto unpacked = result(create("hw.bitcast", array, {result(reg)}));
    mlirValueReplaceAllUsesOfWith(result(anchor), unpacked);
    erase(anchor);
  }

public:
  static void prepare(MlirOperation root) {
    std::vector<MlirOperation> registers;
    for (auto mod : modules(root)) {
      if (kind(mod) != "hw.module")
        continue;
      auto block = mlirRegionGetFirstBlock(mlirOperationGetRegion(mod, 0));
      for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
           op = mlirOperationGetNextInBlock(op)) {
        if (kind(op) == "seq.firreg" && hwTypeIsAArrayType(mlirValueGetType(result(op))) &&
            !mlirAttributeIsNull(mlirOperationGetAttributeByName(op, stringRef("preset"))))
          registers.push_back(op);
      }
    }
    if (registers.empty())
      return;
    for (auto reg : registers)
      ArcPreset(reg).pack();
    project(root, 0, nullptr);
  }
};
