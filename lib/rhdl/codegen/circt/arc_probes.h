// Observe named HW ports in a simulator-private module. Like the other
// operations in a shared module definition, the tap is qualified with the
// instance path by CIRCT when the hierarchy is flattened.
class ArcProbe : private HostRewriter {
  explicit ArcProbe(MlirOperation output) : HostRewriter(output) {}

  void observe(MlirValue value, const string &name, unsigned width) {
    auto type = mlirValueGetType(value);
    if (!mlirTypeIsAInteger(type) || !width || mlirIntegerTypeGetWidth(type) < width)
      fail("incompatible port width");
    if (width < mlirIntegerTypeGetWidth(type)) {
      auto low = mlirIntegerAttrGet(mlirIntegerTypeGet(ctx, 32), 0);
      value = result(create("comb.extract", mlirIntegerTypeGet(ctx, width), {value},
                            {attr("lowBit", low)}));
    }
    auto tag = mlirStringAttrGet(ctx, stringRef(name));
    create("arc.tap", {}, {value}, {attr("names", mlirArrayAttrGet(ctx, 1, &tag))});
  }

  static MlirBlock body(MlirOperation mod) {
    return mlirRegionGetFirstBlock(mlirOperationGetRegion(mod, 0));
  }

public:
  static void insert(MlirOperation root, const string &top, int count, char **args) {
    std::unordered_map<string, MlirOperation> definitions;
    for (auto mod : modules(root))
      if (kind(mod) == "hw.module")
        definitions.emplace(attribute(get(mod, "sym_name")), mod);
    if (!definitions.count(top))
      throw std::runtime_error("Unknown probe root " + top);
    for (int i = 0; i < count; i += 2) {
      string path = args[i], port = path;
      auto width = std::stoul(args[i + 1]);
      auto mod = definitions.at(top);
      for (auto end = port.find('/'); end != string::npos; end = port.find('/')) {
        string instance = port.substr(0, end);
        port.erase(0, end + 1);
        auto op = mlirBlockGetFirstOperation(body(mod));
        while (!mlirOperationIsNull(op) &&
               (kind(op) != "hw.instance" || attribute(get(op, "instanceName")) != instance))
          op = mlirOperationGetNextInBlock(op);
        if (mlirOperationIsNull(op) || !definitions.count(attribute(get(op, "moduleName"))))
          throw std::runtime_error("Unknown instance in probe " + path);
        mod = definitions.at(attribute(get(op, "moduleName")));
      }
      auto t = mlirTypeAttrGetValue(get(mod, "module_type"));
      auto block = body(mod);
      auto output = mlirBlockGetTerminator(block);
      MlirValue value{};
      for (intptr_t j = 0; j < hwModuleTypeGetNumInputs(t); ++j)
        if (str(hwModuleTypeGetInputName(t, j)) == port)
          value = mlirBlockGetArgument(block, j);
      for (intptr_t j = 0; j < hwModuleTypeGetNumOutputs(t); ++j)
        if (str(hwModuleTypeGetOutputName(t, j)) == port)
          value = operand(output, j);
      if (mlirValueIsNull(value) || width > UINT32_MAX)
        throw std::runtime_error("Invalid probe port or width " + path);
      ArcProbe probe(output);
      probe.label = path;
      probe.observe(value, port, width);
    }
  }
};
