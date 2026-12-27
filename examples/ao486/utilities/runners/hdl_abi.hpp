// The generated preamble defines the AO486 port indices, names, and the
// backend-specific model. Both models use the same host bus timing.
static int signal_index(const char *name) {
  if (!name) return -1;
  for (unsigned i = 0; i < SIGNAL_COUNT; ++i)
    if (std::strcmp(name, signal_names[i]) == 0) return static_cast<int>(i);
  return -1;
}

extern "C" {
void *sim_create(const char *, size_t, unsigned, char **error) {
  if (error) *error = nullptr;
  auto *model = new Model();
  model->reset();
  return model;
}

void sim_destroy(Model *model) { delete model; }
void sim_free_error(char *error) { std::free(error); }

int sim_get_caps(Model *model, unsigned *flags) {
  if (!model || !flags) return 0;
  *flags = (1u << 0) | (1u << 6);  // indexed signals and runner
  return 1;
}

int sim_signal(Model *model, unsigned op, const char *name, unsigned idx,
               unsigned long value, unsigned long *out) {
  if (!model || !out) return 0;
  *out = 0;
  if (op < 4) idx = static_cast<unsigned>(signal_index(name));
  if (op == 0) { *out = idx < SIGNAL_COUNT; return 1; }
  if (idx >= SIGNAL_COUNT) return 0;
  switch (op) {
    case 1: *out = idx; return 1;
    case 2: case 4: *out = model->read(idx); return 1;
    case 3: case 5: return model->write(idx, value);
    default: return 0;
  }
}

int sim_exec(Model *model, unsigned op, unsigned long n, unsigned long,
             unsigned long *out, char **) {
  if (!model || !out) return 0;
  *out = 0;
  switch (op) {
    case 0: model->eval(); return 1;
    case 1: case 2: model->eval(); return 1;
    case 5: model->reset(); return 1;
    case 6:
      for (unsigned long i = 0; i < n; ++i) {
        model->write(P_clk, 0); model->eval();
        model->write(P_clk, 1); model->eval();
      }
      *out = n;
      return 1;
    case 7: *out = SIGNAL_COUNT; return 1;
    default: return 0;
  }
}

// TraceSupport in the shared Ruby runtime captures the named ports.
int sim_trace(Model *, unsigned, const char *, unsigned long *) { return 0; }

size_t sim_blob(Model *model, unsigned op, char *buffer, size_t capacity) {
  if (!model || op > 1) return 0;
  const char *names = op == 0 ? input_names : output_names;
  const size_t size = std::strlen(names);
  if (!buffer) return size;
  const size_t count = size < capacity ? size : capacity;
  std::memcpy(buffer, names, count);
  return count;
}

int runner_get_caps(Model *model, unsigned *caps) {
  if (!model || !caps) return 0;
  caps[0] = 7; // AO486. Memory, disk and IO are owned by HostBridge.
  caps[1] = caps[2] = 0;
  caps[3] = 3; // kind and mode
  return 1;
}

uint64_t runner_probe(Model *model, unsigned op, unsigned, unsigned) {
  if (!model) return 0;
  return op == 0 ? 7 : op == 1 ? 1 : 0;
}

// Keep sampling between the two evaluations. Negative means idle and
// leaves the entire 32-bit bus, including 0xffffffff, available for data.
unsigned sim_cycle_low(Model *model, int reset, int irq, int64_t memory_data,
                       int64_t io_data, int io_write_done) {
  model->write(P_clk, 0);
  model->write(P_rst_n, !reset);
  model->write(P_a20_enable, 1);
  model->write(P_cache_disable, 1);
  model->write(P_interrupt_do, irq >= 0);
  model->write(P_interrupt_vector, irq >= 0 ? irq : 0);
  model->write(P_avm_waitrequest, 0);
  model->write(P_avm_readdatavalid, memory_data >= 0);
  model->write(P_avm_readdata, memory_data >= 0 ? memory_data : 0);
  model->write(P_dma_address, 0);
  model->write(P_dma_16bit, 0);
  model->write(P_dma_write, 0);
  model->write(P_dma_writedata, 0);
  model->write(P_dma_read, 0);
  model->write(P_io_read_data, io_data >= 0 ? io_data : 0);
  model->write(P_io_read_done, io_data >= 0);
  model->write(P_io_write_done, io_write_done);
  model->eval();
  return model->read(P_avm_write) | (model->read(P_avm_read) << 1) |
         (model->read(P_io_read_do) << 2) | (model->read(P_io_write_do) << 3) |
         (model->read(P_interrupt_done) << 4);
}

unsigned sim_cycle_high(Model *model, uint64_t *last) {
  model->write(P_clk, 1);
  model->eval();
  const uint64_t sample[] = {
    model->read(P_trace_wr_eip), model->read(P_pipeline_inst__decode_inst__eip),
    model->read(P_trace_arch_eip), model->read(P_trace_cs_cache),
    model->read(P_exception_inst__exc_vector), model->read(P_exception_inst__exc_eip)
  };
  const bool changed = std::memcmp(last, sample, sizeof(sample)) != 0;
  if (changed) std::memcpy(last, sample, sizeof(sample));
  return model->read(P_avm_write) | (changed << 1);
}
}
