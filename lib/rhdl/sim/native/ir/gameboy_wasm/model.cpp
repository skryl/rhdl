// Port offsets and the concrete model type come from the fresh build.
// model_eval is on the hot path. Debug-only outputs are read once per batch.
#include <cstdint>
#include <cstring>
#include "model.hpp"
#ifndef RHDL_ARC
#include "clock.hpp"
#endif

extern "C" {
Model* model_create() { return new Model(); }
void model_destroy(Model* model) { delete model; }

bool model_eval(Model* model, uint32_t* pins, uint32_t phase) {
    drive_inputs(*model, pins);
#ifndef RHDL_ARC
    if (phase == 1 || phase == 3) {
        bool held = fast_dot(*model->rootp, phase == 3);
        sample_bus(*model, pins);
        return held;
    }
    if (phase == 2) synchronize_verilator(*model->rootp);
#endif
    model->eval();
    sample_bus(*model, pins);
    return false;
}

void model_observe(Model* model, uint32_t* pins) {
    observe(*model, pins);
}

uint8_t* model_ram(Model* model, uint32_t bank) {
    return ram(*model, bank);
}
}

#ifdef RHDL_ARC
// This model consists only of integers and memory storage. Fingerprint the
// state schema so a layout change cannot reinterpret old saved register bytes.
extern "C" size_t model_save(Model* model, uint8_t* out, size_t capacity) {
    const auto size = sizeof(schema) + sizeof(model->state);
    if (capacity < size) return 0;
    memcpy(out, schema, sizeof(schema));
    memcpy(out + sizeof(schema), model->state, sizeof(model->state));
    return size;
}
extern "C" bool model_load(Model* model, const uint8_t* bytes, size_t size) {
    if (size != sizeof(schema) + sizeof(model->state) || memcmp(bytes, schema, sizeof(schema))) return false;
    memcpy(model->state, bytes + sizeof(schema), sizeof(model->state));
    return true;
}
#else
// Use the generated --savable field stream. Never copy a C++ object, vtable,
// allocator metadata or pointer from a checkpoint into the simulation.
#include "verilated_save.h"

class Writer final : public VerilatedSerialize {
    bool overflow = false;
public:
    void flush() override { overflow = true; m_cp = m_bufp; }
    const uint8_t* data() const { return m_bufp; }
    size_t length() const { return overflow ? 0 : static_cast<size_t>(m_cp - m_bufp); }
};

class Reader final : public VerilatedDeserialize {
    void fill() override { /* The entire checked fixed-size stream is already in memory. */ }
public:
    bool restore(Model& model, const uint8_t* bytes, size_t size) {
        if (size > bufferSize() - bufferInsertSize()) return false;
        memcpy(m_bufp, bytes, size);
        m_endp = m_bufp + size;
        *this >> model;
        return m_cp == m_endp;
    }
};

extern "C" size_t model_save(Model* model, uint8_t* out, size_t capacity) {
    Writer stream;
    stream << *model;
    if (stream.length() > capacity) return 0;
    memcpy(out, stream.data(), stream.length());
    return stream.length();
}

extern "C" bool model_load(Model* model, const uint8_t* bytes, size_t size) {
    Writer expected;
    expected << *model;
    // Verilator writes didInit, the generated model signature and the
    // context before the fixed-width hardware fields. Validate this entire
    // prefix before it can assert on the signature or consume a string length.
    Writer prefix;
    prefix << true << uint64_t{0} << model->contextp();
    if (!prefix.length() || size < prefix.length() || size != expected.length()
        || memcmp(bytes, expected.data(), prefix.length())) return false;
    Reader stream;
    return stream.restore(*model, bytes, size);
}
#endif
