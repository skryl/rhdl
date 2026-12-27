// Included after the backend defines DUT_* signal accessors.
static void run_cycles_impl(void* raw_ctx, MemState* m, uint32_t n_cycles) {
    for (uint32_t i = 0; i < n_cycles; i++) {
        uart_feed_rx_slot(m);
        virtio_service_queues(m);
        plic_latch_sources(m, m->virtio_irq, uart_irq_pending(m) ? 1 : 0);
        plic_refresh_irq_external(m);

        // --- Phase 1: CLK low, evaluate combinational ---
        DUT_CLK(raw_ctx) = 0;
        DUT_RST(raw_ctx) = 0;
        DUT_IRQ_SOFTWARE(raw_ctx) = m->irq_software;
        DUT_IRQ_TIMER(raw_ctx) = m->irq_timer;
        DUT_IRQ_EXTERNAL(raw_ctx) = m->irq_external;
        DUT_EVAL(raw_ctx);

        // Instruction page table walk
        {
            const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_INST_PTW_ADDR1(raw_ctx));
            if (DUT_INST_PTW_PTE1(raw_ctx) != value) {
                DUT_INST_PTW_PTE1(raw_ctx) = value;
                DUT_EVAL(raw_ctx);
            }
        }
        {
            const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_INST_PTW_ADDR0(raw_ctx));
            if (DUT_INST_PTW_PTE0(raw_ctx) != value) {
                DUT_INST_PTW_PTE0(raw_ctx) = value;
                DUT_EVAL(raw_ctx);
            }
        }

        // Instruction fetch
        {
            const uint32_t value = read_word_le(m->inst_mem, m->mem_mask, DUT_INST_ADDR(raw_ctx));
            if (DUT_INST_DATA(raw_ctx) != value) {
                DUT_INST_DATA(raw_ctx) = value;
                DUT_EVAL(raw_ctx);
            }
        }

        // Data page table walk
        {
            const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_DATA_PTW_ADDR1(raw_ctx));
            if (DUT_DATA_PTW_PTE1(raw_ctx) != value) {
                DUT_DATA_PTW_PTE1(raw_ctx) = value;
                DUT_EVAL(raw_ctx);
            }
        }
        {
            const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_DATA_PTW_ADDR0(raw_ctx));
            if (DUT_DATA_PTW_PTE0(raw_ctx) != value) {
                DUT_DATA_PTW_PTE0(raw_ctx) = value;
                DUT_EVAL(raw_ctx);
            }
        }

        // Data memory / MMIO access
        uint32_t data_addr = DUT_DATA_ADDR(raw_ctx);
        uint32_t data_wdata = DUT_DATA_WDATA(raw_ctx);
        uint32_t data_we = DUT_DATA_WE(raw_ctx);
        uint32_t data_re = DUT_DATA_RE(raw_ctx);
        uint32_t data_funct3 = DUT_DATA_FUNCT3(raw_ctx);
        uint32_t write_addr = data_addr;
        uint32_t write_wdata = data_wdata;
        uint32_t write_we = data_we;
        uint32_t write_funct3 = data_funct3;
        uint32_t read_addr = data_addr;
        uint32_t read_re = data_re;
        uint32_t read_funct3 = data_funct3;

        uint32_t rdata = 0;
        if (is_mmio(data_addr)) {
            if (data_re) rdata = handle_mmio_read(m, data_addr, data_funct3);
        } else {
            if (data_re) rdata = read_mem_funct3(m->data_mem, m->mem_mask, data_addr, data_funct3);
        }

        DUT_DATA_RDATA(raw_ctx) = rdata;
        DUT_IRQ_SOFTWARE(raw_ctx) = m->irq_software;
        DUT_IRQ_TIMER(raw_ctx) = m->irq_timer;
        DUT_IRQ_EXTERNAL(raw_ctx) = m->irq_external;
        DUT_EVAL(raw_ctx);

        // --- Phase 2: CLK high (rising edge) ---
        DUT_CLK(raw_ctx) = 1;
        if (write_we) {
            if (is_mmio(write_addr)) {
                handle_mmio_write(m, write_addr, write_wdata, write_funct3);
                virtio_service_queues(m);
                plic_latch_sources(m, m->virtio_irq, uart_irq_pending(m) ? 1 : 0);
                plic_refresh_irq_external(m);
            } else {
                write_mem_funct3(m->data_mem, m->mem_mask, write_addr, write_wdata, write_funct3);
                write_mem_funct3(m->inst_mem, m->mem_mask, write_addr, write_wdata, write_funct3);
            }
        }
        if (read_re) {
            if (is_uart(read_addr)) {
                handle_uart_read_commit(m, read_addr, read_funct3);
            } else if (is_plic(read_addr)) {
                handle_plic_read_commit(m, read_addr, read_funct3);
            }
        }
        DUT_EVAL(raw_ctx);

        // The next iteration already drives and settles the low phase.
        // Settle here only when returning control to the host.
        if (i + 1 == n_cycles) {
            // --- Phase 3: CLK low, post-edge settle ---
            DUT_CLK(raw_ctx) = 0;
            DUT_IRQ_SOFTWARE(raw_ctx) = m->irq_software;
            DUT_IRQ_TIMER(raw_ctx) = m->irq_timer;
            DUT_IRQ_EXTERNAL(raw_ctx) = m->irq_external;
            DUT_EVAL(raw_ctx);

            // Post-edge instruction page table walk
            {
                const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_INST_PTW_ADDR1(raw_ctx));
                if (DUT_INST_PTW_PTE1(raw_ctx) != value) {
                    DUT_INST_PTW_PTE1(raw_ctx) = value;
                    DUT_EVAL(raw_ctx);
                }
            }
            {
                const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_INST_PTW_ADDR0(raw_ctx));
                if (DUT_INST_PTW_PTE0(raw_ctx) != value) {
                    DUT_INST_PTW_PTE0(raw_ctx) = value;
                    DUT_EVAL(raw_ctx);
                }
            }

            // Post-edge instruction fetch
            {
                const uint32_t value = read_word_le(m->inst_mem, m->mem_mask, DUT_INST_ADDR(raw_ctx));
                if (DUT_INST_DATA(raw_ctx) != value) {
                    DUT_INST_DATA(raw_ctx) = value;
                    DUT_EVAL(raw_ctx);
                }
            }

            // Post-edge data page table walk
            {
                const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_DATA_PTW_ADDR1(raw_ctx));
                if (DUT_DATA_PTW_PTE1(raw_ctx) != value) {
                    DUT_DATA_PTW_PTE1(raw_ctx) = value;
                    DUT_EVAL(raw_ctx);
                }
            }
            {
                const uint32_t value = read_word_le(m->data_mem, m->mem_mask, DUT_DATA_PTW_ADDR0(raw_ctx));
                if (DUT_DATA_PTW_PTE0(raw_ctx) != value) {
                    DUT_DATA_PTW_PTE0(raw_ctx) = value;
                    DUT_EVAL(raw_ctx);
                }
            }

            // Post-edge data read
            data_addr = DUT_DATA_ADDR(raw_ctx);
            data_re = DUT_DATA_RE(raw_ctx);
            data_funct3 = DUT_DATA_FUNCT3(raw_ctx);
            if (is_mmio(data_addr)) {
                rdata = data_re ? handle_mmio_read(m, data_addr, data_funct3) : 0;
            } else {
                rdata = data_re ? read_mem_funct3(m->data_mem, m->mem_mask, data_addr, data_funct3) : 0;
            }
            DUT_DATA_RDATA(raw_ctx) = rdata;
            DUT_IRQ_SOFTWARE(raw_ctx) = m->irq_software;
            DUT_IRQ_TIMER(raw_ctx) = m->irq_timer;
            DUT_IRQ_EXTERNAL(raw_ctx) = m->irq_external;
            DUT_EVAL(raw_ctx);
        }

        // CLINT tick
        m->mtime++;
        m->irq_timer = (m->mtime >= m->mtimecmp) ? 1 : 0;
        m->irq_software = (m->msip & 1) ? 1 : 0;
        virtio_service_queues(m);
        plic_latch_sources(m, m->virtio_irq, uart_irq_pending(m) ? 1 : 0);
        plic_refresh_irq_external(m);
    }
}
