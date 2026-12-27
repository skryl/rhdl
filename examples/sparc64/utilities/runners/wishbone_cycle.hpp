// Shared by the generated SPARC64 Verilator and Arcilator wrappers.
// Sample the request with the clock low and acknowledge it on the next
// cycle. Only acknowledged transactions belong in the external trace.
bool requests_equal(const PendingResponse& lhs, const PendingResponse& rhs) {
  return lhs.valid == rhs.valid && lhs.write == rhs.write &&
         lhs.addr == rhs.addr && lhs.data == rhs.data && lhs.sel == rhs.sel;
}

PendingResponse service_request(SimContext* ctx, const PendingResponse& request) {
  PendingResponse response = request;
  if (!request.valid) return response;
  if (request.write) {
    response.read_data = 0;
    // Delay writes until the corresponding acknowledgement.
  } else {
    bool mapped = false;
    response.read_data = read_wishbone_word(ctx, request.addr, request.sel, &mapped);
    response.unmapped = !mapped;
  }
  return response;
}

void record_acknowledged_response(SimContext* ctx, const PendingResponse& response) {
  if (!response.valid) return;
  if (response.unmapped ||
      (response.write && !write_wishbone_word(ctx, response.addr, response.data, response.sel))) {
    ctx->faults.push_back(FaultRecord{
      ctx->cycles,
      response.write ? 1ULL : 0ULL,
      response.addr,
      response.sel
    });
    ctx->faults_json_dirty = true;
  }
  ctx->trace.push_back(WishboneTraceRecord{
    ctx->cycles,
    response.write ? 1ULL : 0ULL,
    response.addr,
    response.sel,
    response.write ? response.data : 0ULL,
    response.write ? 0ULL : response.read_data
  });
  ctx->trace_json_dirty = true;
}

void step_cycle(SimContext* ctx) {
  bool reset_active = ctx->reset_cycles_remaining > 0;
  PendingResponse acked_response = reset_active ? PendingResponse{} : ctx->pending_response;

  apply_inputs(ctx, reset_active, acked_response.valid ? &acked_response : nullptr);
  eval_bus(ctx);

  if (acked_response.valid) record_acknowledged_response(ctx, acked_response);

  PendingResponse next_response;
  if (!reset_active) {
    PendingResponse request = sample_request(ctx);
    if (!request.valid) request = ctx->deferred_request;
    if (request.valid && !(acked_response.valid && requests_equal(acked_response, request))) {
      next_response = service_request(ctx, request);
    }
  }

  raise_clock(ctx);
  eval_bus(ctx);
  // A request may only be visible during the high phase. Remember it
  // through the next low phase, including repeated identical reads.
  ctx->deferred_request = next_response.valid || reset_active ? PendingResponse{} : sample_request(ctx);
  ctx->pending_response = next_response;
  ctx->cycles += 1;
  if (ctx->reset_cycles_remaining > 0) ctx->reset_cycles_remaining -= 1;
}

static unsigned int run_batch(SimContext* ctx, unsigned int cycles, unsigned int mode) {
  constexpr unsigned int until_mailbox = 2;
  constexpr std::uint64_t status_address = 0x1000;
  for (unsigned int i = 0; i < cycles; ++i) {
    const auto response = ctx->pending_response;
    step_cycle(ctx);
    if (mode != until_mailbox) continue;
    if (!ctx->faults.empty()) return i + 1;
    if (response.valid && response.write && (response.addr & ~7ULL) == status_address) {
      bool mapped = false;
      if (read_wishbone_word(ctx, status_address, 0xFF, &mapped) != 0) return i + 1;
    }
  }
  return cycles;
}

static void ensure_trace_json(SimContext* ctx) {
  if (!ctx->trace_json_dirty) return;
  std::string json = "[";
  for (const auto& r : ctx->trace) {
    if (json.size() > 1) json += ',';
    // Match the native runner's nullable data fields. A legitimate zero
    // word is distinct from the inactive half of the bus.
    char buf[256];
    std::snprintf(buf, sizeof(buf), r.op
      ? R"({"cycle":%llu,"op":"write","addr":%llu,"sel":%llu,"write_data":%llu,"read_data":null})"
      : R"({"cycle":%llu,"op":"read","addr":%llu,"sel":%llu,"write_data":null,"read_data":%llu})",
      (unsigned long long)r.cycle, (unsigned long long)r.addr, (unsigned long long)r.sel,
      (unsigned long long)(r.op ? r.write_data : r.read_data));
    json += buf;
  }
  json += ']';
  ctx->trace_json = std::move(json);
  ctx->trace_json_dirty = false;
}

static void ensure_faults_json(SimContext* ctx) {
  if (!ctx->faults_json_dirty) return;
  std::string json = "[";
  for (std::size_t i = 0; i < ctx->faults.size(); ++i) {
    const auto& f = ctx->faults[i];
    if (i > 0) json += ',';
    char buf[192];
    std::snprintf(buf, sizeof(buf),
      R"({"cycle":%llu,"op":"%s","addr":%llu,"sel":%llu})",
      (unsigned long long)f.cycle,
      f.op == 1 ? "write" : "read",
      (unsigned long long)f.addr,
      (unsigned long long)f.sel);
    json += buf;
  }
  json += ']';
  ctx->faults_json = std::move(json);
  ctx->faults_json_dirty = false;
}
