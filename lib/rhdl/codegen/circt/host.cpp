#include <algorithm>
// Host-only bridge to the pinned MLIR and CIRCT C APIs. No MLIR pointer or
// compiler library crosses into a simulator. The stream is a transient view
// of the verified module, not the on-disk executable format.
#include <circt-c/Dialect/Arc.h>
#include <circt-c/Dialect/Comb.h>
#include <circt-c/Dialect/Debug.h>
#include <circt-c/Dialect/Verif.h>
#include <circt-c/Dialect/HW.h>
#include <circt-c/Dialect/LLHD.h>
#include <circt-c/Dialect/Moore.h>
#include <circt-c/Dialect/SV.h>
#include <circt-c/Dialect/Seq.h>
#include <circt-c/Dialect/Synth.h>
#include <mlir-c/BuiltinAttributes.h>
#include <mlir-c/BuiltinTypes.h>
#include <mlir-c/Dialect/ControlFlow.h>
#include <mlir-c/IR.h>
#include <mlir-c/Pass.h>

#include <cstdint>
#include <initializer_list>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

// Declare the pinned C API entries here. Some releases omit the
// generated includes referenced by the dialect and pass headers.
extern "C" {
MlirPass mlirCreateCIRCTConversionConvertMooreToCore();
MlirPass mlirCreateTransformsCSEPass();
MlirPass mlirCreateTransformsCanonicalizerPass();
MlirPass mlirCreateConversionSCFToControlFlowPass();
MLIR_DECLARE_CAPI_DIALECT_REGISTRATION(Arith, arith);
MLIR_DECLARE_CAPI_DIALECT_REGISTRATION(Func, func);
MLIR_DECLARE_CAPI_DIALECT_REGISTRATION(SCF, scf);
}

namespace {
using std::string;

string str(MlirStringRef s) { return string(s.data, s.length); }
MlirStringRef stringRef(const char *s) { return mlirStringRefCreateFromCString(s); }
MlirStringRef stringRef(const string &s) { return mlirStringRefCreate(s.data(), s.size()); }

void append(MlirStringRef chunk, void *data) {
  static_cast<string *>(data)->append(chunk.data, chunk.length);
}

void number(uint64_t n) {
  if (n > UINT32_MAX)
    throw std::runtime_error("CIRCT view exceeds 32-bit record size");
  for (int i = 0; i != 4; ++i)
    std::cout.put(static_cast<char>(n >> (8 * i)));
}

void field(const string &s) {
  number(s.size());
  std::cout.write(s.data(), s.size());
}

string kind(MlirOperation op) {
  return str(mlirIdentifierStr(mlirOperationGetName(op)));
}

string attribute(MlirAttribute a) {
  if (mlirAttributeIsAString(a))
    return str(mlirStringAttrGetValue(a));
  if (mlirAttributeIsAFlatSymbolRef(a))
    return str(mlirFlatSymbolRefAttrGetValue(a));
  string result;
  mlirAttributePrint(a, append, &result);
  return result;
}

MlirAttribute get(MlirOperation op, const char *name) {
  auto a = mlirOperationGetAttributeByName(op, mlirStringRefCreateFromCString(name));
  if (mlirAttributeIsNull(a))
    throw std::runtime_error(kind(op) + " has no " + name);
  return a;
}

string location(MlirOperation op) {
  string result;
  mlirLocationPrint(mlirOperationGetLocation(op), append, &result);
  return result;
}

struct Span {
  string file, name;
  int line, column, endLine, endColumn;
};

// A fused location represents several valid origins. Preserve both sides of
// call sites and the enclosing NameLoc without parsing printed assembly.
void origins(MlirLocation loc, std::vector<Span> &out, string name = {}) {
  if (mlirLocationIsAFileLineColRange(loc)) {
    out.push_back({
        str(mlirIdentifierStr(mlirLocationFileLineColRangeGetFilename(loc))), name,
        mlirLocationFileLineColRangeGetStartLine(loc),
        mlirLocationFileLineColRangeGetStartColumn(loc),
        mlirLocationFileLineColRangeGetEndLine(loc),
        mlirLocationFileLineColRangeGetEndColumn(loc)});
  } else if (mlirLocationIsAName(loc)) {
    origins(mlirLocationNameGetChildLoc(loc), out,
            str(mlirIdentifierStr(mlirLocationNameGetName(loc))));
  } else if (mlirLocationIsACallSite(loc)) {
    origins(mlirLocationCallSiteGetCallee(loc), out, name);
    origins(mlirLocationCallSiteGetCaller(loc), out, name);
  } else if (mlirLocationIsAFused(loc)) {
    std::vector<MlirLocation> children(mlirLocationFusedGetNumLocations(loc));
    mlirLocationFusedGetLocations(loc, children.data());
    for (auto child : children)
      origins(child, out, name);
  }
}

void spans(MlirOperation op) {
  std::vector<Span> values;
  origins(mlirOperationGetLocation(op), values);
  number(values.size());
  for (const auto &span : values) {
    field(span.file);
    field(span.name);
    number(span.line);
    number(span.column);
    number(span.endLine);
    number(span.endColumn);
  }
}

void type(MlirType t) {
  string spelling;
  mlirTypePrint(t, append, &spelling);
  field(spelling);
  if (seqTypeIsAClock(t))
    number(1);
  else if (mlirTypeIsAInteger(t))
    number(mlirIntegerTypeGetWidth(t));
  else {
    auto width = hwGetBitWidth(t);
    number(width < 0 ? 0 : width);
  }
}

void attrs(MlirOperation op) {
  auto count = mlirOperationGetNumAttributes(op);
  number(count);
  for (intptr_t i = 0; i < count; ++i) {
    auto a = mlirOperationGetAttribute(op, i);
    auto key = str(mlirIdentifierStr(a.name));
    field(key);
    if (key == "parameters" && mlirAttributeIsAArray(a.attribute)) {
      // Parameter names are symbols, and the declared width matters even
      // when an integer attribute has a negative assembly spelling.
      number(3);
      auto n = mlirArrayAttrGetNumElements(a.attribute);
      number(n);
      for (intptr_t j = 0; j < n; ++j) {
        auto param = mlirArrayAttrGetElement(a.attribute, j);
        if (!hwAttrIsAParamDeclAttr(param))
          throw std::runtime_error("Invalid HW parameter declaration");
        field(str(hwParamDeclAttrGetName(param)));
        auto t = hwParamDeclAttrGetType(param);
        auto value = hwParamDeclAttrGetValue(param);
        number(mlirTypeIsAInteger(t) ? mlirIntegerTypeGetWidth(t) : 0);
        field(mlirAttributeIsNull(value) ? "" : attribute(value));
      }
    } else if (mlirAttributeIsAArray(a.attribute)) {
      number(1);
      auto n = mlirArrayAttrGetNumElements(a.attribute);
      number(n);
      for (intptr_t j = 0; j < n; ++j)
        field(attribute(mlirArrayAttrGetElement(a.attribute, j)));
    } else if (mlirAttributeIsADenseBoolArray(a.attribute)) {
      number(2);
      auto n = mlirDenseArrayGetNumElements(a.attribute);
      number(n);
      for (intptr_t j = 0; j < n; ++j)
        number(mlirDenseBoolArrayGetElement(a.attribute, j) ? 1 : 0);
    } else if (mlirAttributeIsADenseI32Array(a.attribute)) {
      number(2);
      auto n = mlirDenseArrayGetNumElements(a.attribute);
      number(n);
      for (intptr_t j = 0; j < n; ++j)
        number(static_cast<uint32_t>(mlirDenseI32ArrayGetElement(a.attribute, j)));
    } else {
      number(0);
      field(attribute(a.attribute));
    }
  }
}

// Allocate IDs by value identity, including forward uses and backedges.
// Port IDs precede operation results. No dependence on SSA printer names.
class ModuleView {
  std::unordered_map<const void *, uint32_t> ids;
  uint32_t id(MlirValue v) {
    return ids.emplace(v.ptr, ids.size()).first->second;
  }

  void operation(MlirOperation op) {
    field(kind(op));
    field(location(op));
    spans(op);
    attrs(op);
    auto inputs = mlirOperationGetNumOperands(op);
    number(inputs);
    for (intptr_t i = 0; i < inputs; ++i)
      number(id(mlirOperationGetOperand(op, i)));
    auto outputs = mlirOperationGetNumResults(op);
    number(outputs);
    for (intptr_t i = 0; i < outputs; ++i) {
      auto value = mlirOperationGetResult(op, i);
      number(id(value));
      auto t = mlirValueGetType(value);
      type(t);
      if (seqTypeIsAFirMem(t)) {
        number(seqFirMemTypeGetDepth(t));
        number(seqFirMemTypeGetWidth(t));
        number(seqFirMemTypeHasMask(t) ? seqFirMemTypeGetMaskWidth(t) : 0);
      } else if (hwTypeIsAArrayType(t)) {
        auto word = hwArrayTypeGetElementType(t);
        number(hwArrayTypeGetSize(t));
        number(mlirTypeIsAInteger(word) ? mlirIntegerTypeGetWidth(word) : 0);
        number(0);
      } else {
        number(0);
        number(0);
        number(0);
      }
    }
    number(mlirOperationGetNumRegions(op));
  }

public:
  void write(MlirOperation mod) {
    field(kind(mod));
    field(location(mod));
    attrs(mod);
    auto t = mlirTypeAttrGetValue(get(mod, "module_type"));
    auto inputs = hwModuleTypeGetNumInputs(t);
    number(inputs);
    for (intptr_t i = 0; i < inputs; ++i) {
      field(str(hwModuleTypeGetInputName(t, i)));
      type(hwModuleTypeGetInputType(t, i));
    }
    auto outputs = hwModuleTypeGetNumOutputs(t);
    number(outputs);
    for (intptr_t i = 0; i < outputs; ++i) {
      field(str(hwModuleTypeGetOutputName(t, i)));
      type(hwModuleTypeGetOutputType(t, i));
    }
    if (kind(mod) != "hw.module") {
      number(0);
      return;
    }
    auto body = mlirRegionGetFirstBlock(mlirOperationGetRegion(mod, 0));
    if (mlirBlockIsNull(body) || mlirBlockGetNumArguments(body) != inputs)
      throw std::runtime_error("Inconsistent hw.module block arguments");
    for (intptr_t i = 0; i < inputs; ++i)
      id(mlirBlockGetArgument(body, i));
    std::vector<MlirOperation> ops;
    for (auto op = mlirBlockGetFirstOperation(body); !mlirOperationIsNull(op);
         op = mlirOperationGetNextInBlock(op))
      ops.push_back(op);
    number(ops.size());
    for (auto op : ops)
      operation(op);
  }
};

std::vector<MlirOperation> modules(MlirOperation root) {
  std::vector<MlirOperation> result;
  auto body = mlirRegionGetFirstBlock(mlirOperationGetRegion(root, 0));
  for (auto op = mlirBlockGetFirstOperation(body); !mlirOperationIsNull(op);
       op = mlirOperationGetNextInBlock(op)) {
    auto name = kind(op);
    if (name == "hw.module" || name == "hw.module.extern" ||
        name == "hw.module.generated")
      result.push_back(op);
  }
  return result;
}

// Parse a generated wrapper against declarations in its own symbol table.
// Link only the definition to the original module, retaining file attributes,
// source locations, unrelated roots and the actual imported implementations.
void linkWrapper(MlirModule target, const string &source) {
  auto ctx = mlirOperationGetContext(mlirModuleGetOperation(target));
  auto package = mlirModuleCreateParse(ctx, stringRef(source));
  if (mlirModuleIsNull(package))
    throw std::runtime_error("Unable to verify generated wrapper");
  MlirOperation found{nullptr};
  for (auto op : modules(mlirModuleGetOperation(package))) {
    if (kind(op) != "hw.module")
      continue;
    if (!mlirOperationIsNull(found)) {
      mlirModuleDestroy(package);
      throw std::runtime_error("Multiple wrapper definitions");
    }
    found = op;
  }
  if (mlirOperationIsNull(found)) {
    mlirModuleDestroy(package);
    throw std::runtime_error("Missing wrapper definition");
  }
  mlirBlockAppendOwnedOperation(mlirModuleGetBody(target), mlirOperationClone(found));
  mlirModuleDestroy(package);
}

void inspect(MlirOperation root) {
  auto list = modules(root);
  field("RHDL-CAPI-4");
  number(list.size());
  for (auto op : list)
    ModuleView().write(op);
}

void runPasses(MlirOperation root, std::initializer_list<MlirPass> passes, const char *failure) {
  auto pm = mlirPassManagerCreate(mlirOperationGetContext(root));
  for (auto pass : passes)
    mlirPassManagerAddOwnedPass(pm, pass);
  auto status = mlirPassManagerRunOnOp(pm, root);
  mlirPassManagerDestroy(pm);
  if (mlirLogicalResultIsFailure(status))
    throw std::runtime_error(failure);
}

void writeBytecode(MlirOperation root) {
  mlirOperationWriteBytecode(root, [](MlirStringRef chunk, void *) {
    std::cout.write(chunk.data, chunk.length);
  }, nullptr);
}

#include "divider.h"

void project(MlirOperation root, int count, char **names, bool synth = false) {
  std::unordered_set<string> keep;
  for (int i = 0; i < count; ++i)
    keep.insert(names[i]);
  auto copy = mlirOperationClone(root);
  for (auto op : modules(copy)) {
    if (!keep.empty() && !keep.count(attribute(get(op, "sym_name")))) {
      mlirOperationRemoveFromParent(op);
      mlirOperationDestroy(op);
    } else if (synth) {
      prepareDividers(op);
    }
  }
  if (!mlirOperationVerify(copy))
    throw std::runtime_error("Invalid CIRCT projection");
  if (synth) {
    writeBytecode(copy);
    mlirOperationDestroy(copy);
    return;
  }
  auto flags = mlirOpPrintingFlagsCreate();
  mlirOpPrintingFlagsEnableDebugInfo(flags, true, false);
  mlirOperationPrintWithFlags(copy, flags, [](MlirStringRef chunk, void *) {
    std::cout.write(chunk.data, chunk.length);
  }, nullptr);
  mlirOpPrintingFlagsDestroy(flags);
  mlirOperationDestroy(copy);
}
#include "rewrite.h"
#include "arc_probes.h"
#include "arc_presets.h"
#include "initializers.h"
#include "lower_processes.h"
#include "resolve_signals.h"
} // namespace

int main(int argc, char **argv) {
  if (argc < 2)
    return 2;
  auto ctx = mlirContextCreate();
  mlirContextEnableMultithreading(ctx, false);
  for (auto d : {mlirGetDialectHandle__hw__(), mlirGetDialectHandle__comb__(), mlirGetDialectHandle__arc__(),
                 mlirGetDialectHandle__seq__(), mlirGetDialectHandle__sv__(),
                 mlirGetDialectHandle__llhd__(), mlirGetDialectHandle__synth__(),
                 mlirGetDialectHandle__debug__(), mlirGetDialectHandle__verif__(),
                 mlirGetDialectHandle__cf__(), mlirGetDialectHandle__moore__(),
                 mlirGetDialectHandle__arith__(), mlirGetDialectHandle__func__(),
                 mlirGetDialectHandle__scf__()})
    mlirDialectHandleLoadDialect(d, ctx);

  string source(std::istreambuf_iterator<char>(std::cin), {});
  string wrapper;
  if (string(argv[1]) == "link-wrapper") {
    if (argc != 3)
      return 2;
    auto length = std::stoull(argv[2]);
    if (!length || length >= source.size())
      return 2;
    wrapper = source.substr(length);
    source.resize(length);
  }
  auto mod = mlirModuleCreateParse(ctx, stringRef(source));
  int status = 0;
  try {
    if (mlirModuleIsNull(mod) || !mlirOperationVerify(mlirModuleGetOperation(mod)))
      throw std::runtime_error("Unable to read verified CIRCT module");
    auto root = mlirModuleGetOperation(mod);
    if (string(argv[1]) == "inspect")
      inspect(root);
    else if (string(argv[1]) == "arc-presets")
      ArcPreset::prepare(root);
#ifdef RHDL_IMPORT_PASSES
    else if (string(argv[1]) == "materialize-initializers")
      Initializers(root).materialize();
    else if (string(argv[1]) == "lower-scf") {
      // LLHD must wrap module-level procedural ops first. Lowering SCF
      // earlier can introduce illegal control-flow blocks in hw.module.
      runPasses(root, {mlirCreateConversionSCFToControlFlowPass()}, "SCF to CF conversion failed");
      writeBytecode(root);
    }
#endif
    else if (string(argv[1]) == "attach-presets")
      Initializers(root).attachPresets();
    else if (string(argv[1]) == "link-wrapper") {
      linkWrapper(mod, wrapper);
      project(root, 0, argv);
    } else if (string(argv[1]) == "tap-ports") {
      if (argc < 3 || (argc - 3) % 2)
        throw std::runtime_error("Expected a top and path/width pairs");
      ArcProbe::insert(root, argv[2], argc - 3, argv + 3);
      project(root, 0, nullptr);
    } else if (string(argv[1]) == "export-modules") {
      for (auto op : modules(root))
        if (kind(op) == "hw.module")
          mlirOperationRemoveAttributeByName(op, stringRef("sym_visibility"));
      project(root, 0, nullptr);
    } else if (string(argv[1]) == "lower-processes")
      lowerProcesses(root);
    else if (string(argv[1]) == "resolve-signals")
      resolveSignals(root, argc - 2, argv + 2);
    else if (string(argv[1]) == "synth-input")
      project(root, argc - 2, argv + 2, true);
    else if (string(argv[1]) == "project")
      project(root, argc - 2, argv + 2);
    else
      throw std::runtime_error("Unknown CIRCT host operation");
  } catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    status = 1;
  }
  if (!mlirModuleIsNull(mod))
    mlirModuleDestroy(mod);
  mlirContextDestroy(ctx);
  return status;
}
