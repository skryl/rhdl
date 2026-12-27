// Shared C API helpers for local, typed rewrites in a verified HW module.
class HostRewriter {
protected:
  MlirOperation anchor;
  MlirContext ctx;
  MlirLocation loc;
  string label;

  explicit HostRewriter(MlirOperation op)
      : anchor(op), ctx(mlirOperationGetContext(op)), loc(mlirOperationGetLocation(op)) {}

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
};
