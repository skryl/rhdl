// The pinned Moore-to-LLHD pipeline drops a variable's declaration value
// when the signal becomes a firreg. Represent the same one-shot assignment
// explicitly. The normal LLHD driver resolver can then attach the preset to
// the clocked value using SSA identity, including inside specialized modules.
class VariableInitializer : private HostRewriter {
  MlirOperation statement(const char *name, MlirValue *args = nullptr,
                          intptr_t count = 0) const {
    auto state = mlirOperationStateGet(stringRef(name), loc);
    if (count)
      mlirOperationStateAddOperands(&state, count, args);
    auto op = mlirOperationCreate(&state);
    if (mlirOperationIsNull(op))
      fail(string("cannot build ") + name);
    return op;
  }

public:
  explicit VariableInitializer(MlirOperation var) : HostRewriter(var) {
    if (mlirOperationGetNumOperands(var) != 1 || !is(operand(var, 0), "moore.constant"))
      return;
    auto target = result(var);
    auto uses = users(target);
    if (std::none_of(uses.begin(), uses.end(), [target](MlirOperation op) {
          return kind(op) == "moore.nonblocking_assign" &&
                 mlirValueEqual(operand(op, 0), target);
        }))
      return;

    label = "Verilog declaration";
    MlirValue args[] = {target, operand(var, 0)};
    auto block = mlirBlockCreate(0, nullptr, nullptr);
    mlirBlockAppendOwnedOperation(block, statement("moore.blocking_assign", args, 2));
    mlirBlockAppendOwnedOperation(block, statement("moore.return"));
    auto region = mlirRegionCreate();
    mlirRegionAppendOwnedBlock(region, block);
    auto state = mlirOperationStateGet(stringRef("moore.procedure"), loc);
    // moore::ProcedureKind::Initial in firtool-1.143.0.
    auto initial = attr("kind", mlirIntegerAttrGet(mlirIntegerTypeGet(ctx, 32), 0));
    mlirOperationStateAddAttributes(&state, 1, &initial);
    mlirOperationStateAddOwnedRegions(&state, 1, &region);
    auto proc = mlirOperationCreate(&state);
    if (mlirOperationIsNull(proc))
      fail("cannot build initial procedure");
    mlirOperationSetOperands(var, 0, nullptr);
    mlirBlockInsertOwnedOperationAfter(mlirOperationGetBlock(var), var, proc);
  }
};

void materializeInitializers(MlirOperation root) {
  auto body = mlirRegionGetFirstBlock(mlirOperationGetRegion(root, 0));
  for (auto mod = mlirBlockGetFirstOperation(body); !mlirOperationIsNull(mod);
       mod = mlirOperationGetNextInBlock(mod)) {
    if (kind(mod) != "moore.module")
      continue;
    auto block = mlirRegionGetFirstBlock(mlirOperationGetRegion(mod, 0));
    if (mlirBlockIsNull(block))
      continue;
    for (auto op = mlirBlockGetFirstOperation(block); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op)) {
      if (kind(op) == "moore.variable")
        VariableInitializer{op};
    }
  }
  if (!mlirOperationVerify(root))
    throw std::runtime_error("Invalid initialized Moore module");
  mlirOperationWriteBytecode(root, [](MlirStringRef chunk, void *) {
    std::cout.write(chunk.data, chunk.length);
  }, nullptr);
}
