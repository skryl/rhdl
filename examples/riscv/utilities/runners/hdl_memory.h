// Shared memory and devices for the native and WASM RISC-V HDL runners.
// ---- Memory & MMIO state ----
#define MEM_TYPE_INST 0
#define MEM_TYPE_DATA 1
#define FUNCT3_BYTE 0u
#define FUNCT3_HALF 1u
#define FUNCT3_WORD 2u
#define FUNCT3_BYTE_U 4u
#define FUNCT3_HALF_U 5u

// CLINT addresses
#define CLINT_BASE        0x02000000u
#define CLINT_MSIP        (CLINT_BASE + 0x0000u)
#define CLINT_MTIMECMP_LO (CLINT_BASE + 0x4000u)
#define CLINT_MTIMECMP_HI (CLINT_BASE + 0x4004u)
#define CLINT_MTIME_LO    (CLINT_BASE + 0xBFF8u)
#define CLINT_MTIME_HI    (CLINT_BASE + 0xBFFCu)

// PLIC addresses
#define PLIC_BASE               0x0C000000u
#define PLIC_PRIORITY_1         (PLIC_BASE + 0x0004u)
#define PLIC_PRIORITY_10        (PLIC_BASE + 0x0028u)
#define PLIC_PENDING            (PLIC_BASE + 0x1000u)
#define PLIC_ENABLE             (PLIC_BASE + 0x2000u)
#define PLIC_SENABLE            (PLIC_BASE + 0x2080u)
#define PLIC_THRESHOLD          (PLIC_BASE + 0x200000u)
#define PLIC_STHRESHOLD         (PLIC_BASE + 0x201000u)
#define PLIC_CLAIM_COMPLETE     (PLIC_BASE + 0x200004u)
#define PLIC_SCLAIM_COMPLETE    (PLIC_BASE + 0x201004u)

// UART 16550 addresses
#define UART_BASE         0x10000000u
#define UART_THR          (UART_BASE + 0)
#define UART_IER          (UART_BASE + 1)
#define UART_IIR          (UART_BASE + 2)
#define UART_LCR          (UART_BASE + 3)
#define UART_MCR          (UART_BASE + 4)
#define UART_LSR          (UART_BASE + 5)
#define UART_MSR          (UART_BASE + 6)
#define UART_SCR          (UART_BASE + 7)

// VirtIO block MMIO addresses
#define VIRTIO_BASE                  0x10001000u
#define VIRTIO_MAGIC_VALUE           (VIRTIO_BASE + 0x000u)
#define VIRTIO_VERSION               (VIRTIO_BASE + 0x004u)
#define VIRTIO_DEVICE_ID             (VIRTIO_BASE + 0x008u)
#define VIRTIO_VENDOR_ID_ADDR        (VIRTIO_BASE + 0x00Cu)
#define VIRTIO_DEVICE_FEATURES       (VIRTIO_BASE + 0x010u)
#define VIRTIO_DEVICE_FEATURES_SEL   (VIRTIO_BASE + 0x014u)
#define VIRTIO_DRIVER_FEATURES       (VIRTIO_BASE + 0x020u)
#define VIRTIO_DRIVER_FEATURES_SEL   (VIRTIO_BASE + 0x024u)
#define VIRTIO_GUEST_PAGE_SIZE       (VIRTIO_BASE + 0x028u)
#define VIRTIO_QUEUE_SEL             (VIRTIO_BASE + 0x030u)
#define VIRTIO_QUEUE_NUM_MAX_ADDR    (VIRTIO_BASE + 0x034u)
#define VIRTIO_QUEUE_NUM             (VIRTIO_BASE + 0x038u)
#define VIRTIO_QUEUE_ALIGN           (VIRTIO_BASE + 0x03Cu)
#define VIRTIO_QUEUE_PFN             (VIRTIO_BASE + 0x040u)
#define VIRTIO_QUEUE_READY           (VIRTIO_BASE + 0x044u)
#define VIRTIO_QUEUE_NOTIFY          (VIRTIO_BASE + 0x050u)
#define VIRTIO_INTERRUPT_STATUS      (VIRTIO_BASE + 0x060u)
#define VIRTIO_INTERRUPT_ACK         (VIRTIO_BASE + 0x064u)
#define VIRTIO_STATUS                (VIRTIO_BASE + 0x070u)
#define VIRTIO_QUEUE_DESC_LOW        (VIRTIO_BASE + 0x080u)
#define VIRTIO_QUEUE_DESC_HIGH       (VIRTIO_BASE + 0x084u)
#define VIRTIO_QUEUE_DRIVER_LOW      (VIRTIO_BASE + 0x090u)
#define VIRTIO_QUEUE_DRIVER_HIGH     (VIRTIO_BASE + 0x094u)
#define VIRTIO_QUEUE_DEVICE_LOW      (VIRTIO_BASE + 0x0A0u)
#define VIRTIO_QUEUE_DEVICE_HIGH     (VIRTIO_BASE + 0x0A4u)
#define VIRTIO_CONFIG_GENERATION     (VIRTIO_BASE + 0x0FCu)
#define VIRTIO_CONFIG_CAPACITY_LOW   (VIRTIO_BASE + 0x100u)
#define VIRTIO_CONFIG_CAPACITY_HIGH  (VIRTIO_BASE + 0x104u)
#define VIRTIO_MMIO_END              (VIRTIO_BASE + 0x1104u)

#define VIRTIO_MAGIC_CONST 0x74726976u
#define VIRTIO_VENDOR_CONST 0x554D4551u
#define VIRTIO_STATUS_DRIVER_OK 0x04u
#define VIRTIO_INTERRUPT_USED_BUFFER 0x01u
#define VIRTIO_DESC_F_NEXT 0x0001u
#define VIRTIO_REQ_T_IN 0u
#define VIRTIO_REQ_T_OUT 1u
#define VIRTIO_SECTOR_BYTES 512ull
#define VIRTIO_QUEUE_NUM_MAX 8u
#define DEFAULT_DISK_BYTES (8u * 1024u * 1024u)
#define UART_RX_QUEUE_CAPACITY 65536u
#define MASK64 0xFFFFFFFFFFFFFFFFull

struct VirtioDesc {
    uint64_t addr;
    uint32_t len;
    uint16_t flags;
    uint16_t next;
};

struct MemState {
    uint8_t* inst_mem;
    uint8_t* data_mem;
    uint8_t* disk;
    uint32_t mem_size;
    uint32_t mem_mask;
    uint32_t disk_size;
    // CLINT
    uint64_t mtime;
    uint64_t mtimecmp;
    uint32_t msip;
    // IRQ outputs to DUT
    uint8_t irq_timer;
    uint8_t irq_software;
    uint8_t irq_external;
    // PLIC
    uint32_t plic_priority1;
    uint32_t plic_priority10;
    uint32_t plic_pending1;
    uint32_t plic_pending10;
    uint32_t plic_enable1;
    uint32_t plic_enable10;
    uint32_t plic_threshold;
    uint32_t plic_in_service_id;
    uint8_t plic_prev_source1;
    uint8_t plic_prev_source10;
    // UART
    uint8_t uart_rbr;
    uint8_t uart_ier;
    uint8_t uart_lcr;
    uint8_t uart_mcr;
    uint8_t uart_dll;
    uint8_t uart_dlm;
    uint8_t uart_scr;
    uint8_t uart_rx_ready;
    uint8_t uart_tx_data_reg;
    uint8_t uart_tx_irq_pending;
    uint8_t uart_rx_queue[UART_RX_QUEUE_CAPACITY];
    uint32_t uart_rx_head;
    uint32_t uart_rx_tail;
    uint32_t uart_rx_count;
    uint8_t* uart_tx_bytes;
    uint32_t uart_tx_len;
    uint32_t uart_tx_cap;
    // VirtIO block
    uint32_t virtio_device_features_sel;
    uint32_t virtio_driver_features_sel;
    uint32_t virtio_driver_features_0;
    uint32_t virtio_driver_features_1;
    uint32_t virtio_guest_page_size;
    uint32_t virtio_queue_sel;
    uint16_t virtio_queue_num;
    uint32_t virtio_queue_ready;
    uint64_t virtio_queue_desc;
    uint64_t virtio_queue_driver;
    uint64_t virtio_queue_device;
    uint32_t virtio_queue_pfn;
    uint32_t virtio_queue_align;
    uint32_t virtio_status;
    uint32_t virtio_interrupt_status;
    uint8_t virtio_notify_pending;
    uint16_t virtio_last_avail_idx;
    uint8_t virtio_irq;
};

static void virtio_reset_state(MemState* m) {
    m->virtio_device_features_sel = 0;
    m->virtio_driver_features_sel = 0;
    m->virtio_driver_features_0 = 0;
    m->virtio_driver_features_1 = 0;
    m->virtio_guest_page_size = 0;
    m->virtio_queue_sel = 0;
    m->virtio_queue_num = 0;
    m->virtio_queue_ready = 0;
    m->virtio_queue_desc = 0;
    m->virtio_queue_driver = 0;
    m->virtio_queue_device = 0;
    m->virtio_queue_pfn = 0;
    m->virtio_queue_align = 0;
    m->virtio_status = 0;
    m->virtio_interrupt_status = 0;
    m->virtio_notify_pending = 0;
    m->virtio_last_avail_idx = 0;
    m->virtio_irq = 0;
}

static void mem_init(MemState* m, uint32_t size) {
    m->inst_mem = (uint8_t*)calloc(size, 1);
    m->data_mem = (uint8_t*)calloc(size, 1);
    m->disk = (uint8_t*)calloc(DEFAULT_DISK_BYTES, 1);
    m->mem_size = size;
    m->mem_mask = size - 1;
    m->disk_size = DEFAULT_DISK_BYTES;
    m->mtime = 0;
    m->mtimecmp = MASK64;
    m->msip = 0;
    m->irq_timer = 0;
    m->irq_software = 0;
    m->irq_external = 0;
    m->plic_priority1 = 0;
    m->plic_priority10 = 0;
    m->plic_pending1 = 0;
    m->plic_pending10 = 0;
    m->plic_enable1 = 0;
    m->plic_enable10 = 0;
    m->plic_threshold = 0;
    m->plic_in_service_id = 0;
    m->plic_prev_source1 = 0;
    m->plic_prev_source10 = 0;
    m->uart_rbr = 0;
    m->uart_ier = 0;
    m->uart_lcr = 0;
    m->uart_mcr = 0;
    m->uart_dll = 0;
    m->uart_dlm = 0;
    m->uart_scr = 0;
    m->uart_rx_ready = 0;
    m->uart_tx_data_reg = 0;
    m->uart_tx_irq_pending = 0;
    m->uart_rx_head = 0;
    m->uart_rx_tail = 0;
    m->uart_rx_count = 0;
    m->uart_tx_cap = 1024;
    m->uart_tx_len = 0;
    m->uart_tx_bytes = (uint8_t*)malloc(m->uart_tx_cap);
    virtio_reset_state(m);
}

static void mem_free(MemState* m) {
    free(m->inst_mem);
    free(m->data_mem);
    free(m->disk);
    free(m->uart_tx_bytes);
}

static void load_mem(MemState* m, int mem_type, const uint8_t* data, uint32_t size, uint32_t base) {
    uint8_t* target = (mem_type == MEM_TYPE_INST) ? m->inst_mem : m->data_mem;
    for (uint32_t i = 0; i < size; i++) {
        target[(base + i) & m->mem_mask] = data[i];
    }
}

static int disk_load(MemState* m, const uint8_t* data, uint32_t size, uint32_t base) {
    if (!data || size == 0) return 0;
    if (base >= m->disk_size) return 0;
    uint32_t limit = m->disk_size - base;
    uint32_t count = size < limit ? size : limit;
    memcpy(m->disk + base, data, count);
    return (int)count;
}

static uint8_t disk_read_byte(MemState* m, uint32_t offset) {
    if (offset >= m->disk_size) return 0;
    return m->disk[offset];
}

static inline uint32_t read_word_le(const uint8_t* mem, uint32_t mask, uint32_t addr) {
    uint32_t a = addr & mask;
    return (uint32_t)mem[a] | ((uint32_t)mem[(a+1)&mask] << 8) |
           ((uint32_t)mem[(a+2)&mask] << 16) | ((uint32_t)mem[(a+3)&mask] << 24);
}

static inline uint16_t read_half_le(const uint8_t* mem, uint32_t mask, uint32_t addr) {
    uint32_t a = addr & mask;
    return (uint16_t)mem[a] | ((uint16_t)mem[(a+1)&mask] << 8);
}

static inline void write_word_le(uint8_t* mem, uint32_t mask, uint32_t addr, uint32_t val) {
    uint32_t a = addr & mask;
    mem[a] = (uint8_t)val;
    mem[(a+1)&mask] = (uint8_t)(val >> 8);
    mem[(a+2)&mask] = (uint8_t)(val >> 16);
    mem[(a+3)&mask] = (uint8_t)(val >> 24);
}

static inline uint32_t read_mem_funct3(const uint8_t* mem, uint32_t mask, uint32_t addr, uint32_t funct3) {
    uint32_t a = addr & mask;
    switch (funct3) {
    case 0: { uint8_t v = mem[a]; return (v & 0x80) ? (v | 0xFFFFFF00u) : v; }
    case 1: { uint16_t v = (uint16_t)mem[a] | ((uint16_t)mem[(a+1)&mask] << 8);
              return (v & 0x8000) ? (v | 0xFFFF0000u) : v; }
    case 2: return read_word_le(mem, mask, addr);
    case 4: return mem[a];
    case 5: return (uint32_t)mem[a] | ((uint32_t)mem[(a+1)&mask] << 8);
    default: return 0;
    }
}

static inline void write_mem_funct3(uint8_t* mem, uint32_t mask, uint32_t addr, uint32_t val, uint32_t funct3) {
    uint32_t a = addr & mask;
    switch (funct3) {
    case 0: case 4: mem[a] = (uint8_t)val; break;
    case 1: case 5: mem[a] = (uint8_t)val; mem[(a+1)&mask] = (uint8_t)(val >> 8); break;
    case 2: mem[a]=(uint8_t)val; mem[(a+1)&mask]=(uint8_t)(val>>8);
            mem[(a+2)&mask]=(uint8_t)(val>>16); mem[(a+3)&mask]=(uint8_t)(val>>24); break;
    }
}

static inline int is_clint(uint32_t a) {
    return a == CLINT_MSIP || a == CLINT_MTIMECMP_LO || a == CLINT_MTIMECMP_HI ||
           a == CLINT_MTIME_LO || a == CLINT_MTIME_HI;
}

static inline int is_uart(uint32_t a) {
    return a >= UART_BASE && a <= UART_SCR;
}

static inline int is_plic(uint32_t a) {
    switch (a) {
    case PLIC_PRIORITY_1:
    case PLIC_PRIORITY_10:
    case PLIC_PENDING:
    case PLIC_ENABLE:
    case PLIC_SENABLE:
    case PLIC_THRESHOLD:
    case PLIC_STHRESHOLD:
    case PLIC_CLAIM_COMPLETE:
    case PLIC_SCLAIM_COMPLETE:
        return 1;
    default:
        return 0;
    }
}

static inline int is_virtio(uint32_t a) {
    switch (a) {
    case VIRTIO_MAGIC_VALUE:
    case VIRTIO_VERSION:
    case VIRTIO_DEVICE_ID:
    case VIRTIO_VENDOR_ID_ADDR:
    case VIRTIO_DEVICE_FEATURES:
    case VIRTIO_DEVICE_FEATURES_SEL:
    case VIRTIO_DRIVER_FEATURES:
    case VIRTIO_DRIVER_FEATURES_SEL:
    case VIRTIO_GUEST_PAGE_SIZE:
    case VIRTIO_QUEUE_SEL:
    case VIRTIO_QUEUE_NUM_MAX_ADDR:
    case VIRTIO_QUEUE_NUM:
    case VIRTIO_QUEUE_ALIGN:
    case VIRTIO_QUEUE_PFN:
    case VIRTIO_QUEUE_READY:
    case VIRTIO_QUEUE_NOTIFY:
    case VIRTIO_INTERRUPT_STATUS:
    case VIRTIO_INTERRUPT_ACK:
    case VIRTIO_STATUS:
    case VIRTIO_QUEUE_DESC_LOW:
    case VIRTIO_QUEUE_DESC_HIGH:
    case VIRTIO_QUEUE_DRIVER_LOW:
    case VIRTIO_QUEUE_DRIVER_HIGH:
    case VIRTIO_QUEUE_DEVICE_LOW:
    case VIRTIO_QUEUE_DEVICE_HIGH:
    case VIRTIO_CONFIG_GENERATION:
    case VIRTIO_CONFIG_CAPACITY_LOW:
    case VIRTIO_CONFIG_CAPACITY_HIGH:
        return 1;
    default:
        return 0;
    }
}

static inline int is_mmio(uint32_t a) {
    return is_clint(a) || is_uart(a) || is_plic(a) || is_virtio(a);
}

static uint32_t handle_clint_read(MemState* m, uint32_t addr) {
    switch (addr) {
    case CLINT_MSIP:        return m->msip;
    case CLINT_MTIMECMP_LO: return (uint32_t)(m->mtimecmp);
    case CLINT_MTIMECMP_HI: return (uint32_t)(m->mtimecmp >> 32);
    case CLINT_MTIME_LO:    return (uint32_t)(m->mtime);
    case CLINT_MTIME_HI:    return (uint32_t)(m->mtime >> 32);
    default: return 0;
    }
}

static void handle_clint_write(MemState* m, uint32_t addr, uint32_t val) {
    switch (addr) {
    case CLINT_MSIP:        m->msip = val & 1; break;
    case CLINT_MTIMECMP_LO: m->mtimecmp = (m->mtimecmp & 0xFFFFFFFF00000000ull) | val; break;
    case CLINT_MTIMECMP_HI: m->mtimecmp = (m->mtimecmp & 0x00000000FFFFFFFFull) | ((uint64_t)val << 32); break;
    case CLINT_MTIME_LO:    m->mtime = (m->mtime & 0xFFFFFFFF00000000ull) | val; break;
    case CLINT_MTIME_HI:    m->mtime = (m->mtime & 0x00000000FFFFFFFFull) | ((uint64_t)val << 32); break;
    }
}

static inline int uart_access_ok(uint32_t funct3) {
    return funct3 == FUNCT3_WORD || funct3 == FUNCT3_BYTE || funct3 == FUNCT3_BYTE_U;
}

static inline int uart_rx_queue_push_byte(MemState* m, uint8_t byte) {
    if (m->uart_rx_count >= UART_RX_QUEUE_CAPACITY) return 0;
    m->uart_rx_queue[m->uart_rx_tail] = byte;
    m->uart_rx_tail = (m->uart_rx_tail + 1) % UART_RX_QUEUE_CAPACITY;
    m->uart_rx_count++;
    return 1;
}

static void uart_rx_queue_push_bytes(MemState* m, const uint8_t* data, uint32_t len) {
    if (!data || len == 0) return;
    for (uint32_t i = 0; i < len; i++) {
        if (!uart_rx_queue_push_byte(m, data[i])) break;
    }
}

static inline int uart_rx_queue_pop_byte(MemState* m, uint8_t* out) {
    if (m->uart_rx_count == 0) return 0;
    if (out) *out = m->uart_rx_queue[m->uart_rx_head];
    m->uart_rx_head = (m->uart_rx_head + 1) % UART_RX_QUEUE_CAPACITY;
    m->uart_rx_count--;
    return 1;
}

static inline void uart_feed_rx_slot(MemState* m) {
    if (m->uart_rx_ready) return;
    uint8_t next = 0;
    if (uart_rx_queue_pop_byte(m, &next)) {
        m->uart_rbr = next;
        m->uart_rx_ready = 1;
    }
}

static inline int uart_tx_append(MemState* m, uint8_t byte) {
    if (m->uart_tx_len >= m->uart_tx_cap) {
        uint32_t next_cap = m->uart_tx_cap < 1024 ? 1024 : m->uart_tx_cap * 2;
        uint8_t* resized = (uint8_t*)realloc(m->uart_tx_bytes, next_cap);
        if (!resized) return 0;
        m->uart_tx_bytes = resized;
        m->uart_tx_cap = next_cap;
    }
    m->uart_tx_bytes[m->uart_tx_len++] = byte;
    return 1;
}

static inline int uart_rx_irq_pending(MemState* m) {
    return ((m->uart_ier & 0x1u) != 0u) && m->uart_rx_ready;
}

static inline int uart_tx_irq_pending(MemState* m) {
    return m->uart_tx_irq_pending != 0;
}

static inline int uart_irq_pending(MemState* m) {
    return uart_rx_irq_pending(m) || uart_tx_irq_pending(m);
}

static inline uint8_t uart_iir(MemState* m) {
    if (uart_rx_irq_pending(m)) return 0x04;
    if (uart_tx_irq_pending(m)) return 0x02;
    return 0x01;
}

static inline uint8_t uart_lsr(MemState* m) {
    return (uint8_t)(0x60u | (m->uart_rx_ready ? 0x01u : 0x00u));
}

static uint32_t handle_uart_read(MemState* m, uint32_t addr, uint32_t funct3) {
    if (!uart_access_ok(funct3)) return 0;

    uint32_t reg_offset = addr & 0x7u;
    int dlab = (m->uart_lcr & 0x80u) != 0;
    uint8_t iir = uart_iir(m);
    uint8_t read_byte = 0;

    switch (reg_offset) {
    case 0: // THR/RBR/DLL
        if (dlab) {
            read_byte = m->uart_dll;
        } else {
            read_byte = m->uart_rbr;
        }
        break;
    case 1: // IER/DLM
        read_byte = dlab ? m->uart_dlm : m->uart_ier;
        break;
    case 2: // IIR/FCR
        read_byte = iir;
        break;
    case 3:
        read_byte = m->uart_lcr;
        break;
    case 4:
        read_byte = m->uart_mcr;
        break;
    case 5:
        read_byte = uart_lsr(m);
        break;
    case 6:
        read_byte = 0;
        break;
    case 7:
        read_byte = m->uart_scr;
        break;
    default:
        read_byte = 0;
        break;
    }

    if (funct3 == FUNCT3_BYTE) {
        int8_t s = (int8_t)read_byte;
        return (uint32_t)(int32_t)s;
    }
    return (uint32_t)read_byte;
}

static void handle_uart_write(MemState* m, uint32_t addr, uint32_t val, uint32_t funct3) {
    if (!uart_access_ok(funct3)) return;

    uint32_t reg_offset = addr & 0x7u;
    uint8_t write_byte = (uint8_t)(val & 0xFFu);
    int dlab = (m->uart_lcr & 0x80u) != 0;

    switch (reg_offset) {
    case 0: // THR/RBR/DLL
        if (dlab) {
            m->uart_dll = write_byte;
        } else {
            m->uart_tx_data_reg = write_byte;
            uart_tx_append(m, write_byte);
            m->uart_tx_irq_pending = ((m->uart_ier & 0x2u) != 0u) ? 1 : 0;
        }
        break;
    case 1: // IER/DLM
        if (dlab) {
            m->uart_dlm = write_byte;
        } else {
            m->uart_ier = write_byte & 0x0Fu;
            if ((m->uart_ier & 0x2u) == 0u) m->uart_tx_irq_pending = 0;
        }
        break;
    case 2: // IIR/FCR
        if ((write_byte & 0x2u) != 0u) m->uart_rx_ready = 0;
        break;
    case 3:
        m->uart_lcr = write_byte;
        break;
    case 4:
        m->uart_mcr = write_byte;
        break;
    case 7:
        m->uart_scr = write_byte;
        break;
    default:
        break;
    }
}

static void handle_uart_read_commit(MemState* m, uint32_t addr, uint32_t funct3) {
    if (!uart_access_ok(funct3)) return;

    uint32_t reg_offset = addr & 0x7u;
    int dlab = (m->uart_lcr & 0x80u) != 0;
    uint8_t iir = uart_iir(m);

    if (reg_offset == 0u && !dlab && m->uart_rx_ready) {
        m->uart_rx_ready = 0;
    }
    if (reg_offset == 2u && iir == 0x02u) {
        m->uart_tx_irq_pending = 0;
    }
}

static uint32_t uart_tx_len(MemState* m) {
    return m->uart_tx_len;
}

static uint32_t uart_tx_copy(MemState* m, uint8_t* out, uint32_t max_len) {
    if (!out || max_len == 0 || m->uart_tx_len == 0) return 0;
    uint32_t n = m->uart_tx_len < max_len ? m->uart_tx_len : max_len;
    memcpy(out, m->uart_tx_bytes, n);
    return n;
}

static void uart_tx_clear(MemState* m) {
    m->uart_tx_len = 0;
}

static inline uint8_t virtio_irq_asserted(MemState* m) {
    return (m->virtio_interrupt_status & 0x3u) != 0u ? 1u : 0u;
}

static inline uint64_t virtio_capacity_sectors(MemState* m) {
    return ((uint64_t)m->disk_size) / VIRTIO_SECTOR_BYTES;
}

static inline uint32_t virtio_device_features_for_sel(MemState* m, uint32_t sel) {
    (void)m;
    (void)sel;
    return 0;
}

static inline uint64_t virtio_legacy_page_size(MemState* m) {
    return m->virtio_guest_page_size == 0 ? 4096ull : (uint64_t)m->virtio_guest_page_size;
}

static inline uint64_t virtio_align_up(uint64_t value, uint64_t align) {
    if (align <= 1ull) return value;
    if ((align & (align - 1ull)) == 0ull) {
        uint64_t mask = align - 1ull;
        return (value + mask) & ~mask;
    }
    uint64_t rem = value % align;
    return rem == 0ull ? value : (value + (align - rem));
}

static inline uint64_t virtio_legacy_queue_desc(MemState* m) {
    return ((uint64_t)m->virtio_queue_pfn) * virtio_legacy_page_size(m);
}

static inline uint64_t virtio_legacy_queue_driver(MemState* m) {
    return virtio_legacy_queue_desc(m) + ((uint64_t)m->virtio_queue_num * 16ull);
}

static inline uint64_t virtio_legacy_queue_device(MemState* m) {
    uint64_t avail_base = virtio_legacy_queue_driver(m);
    uint64_t avail_bytes = 6ull + ((uint64_t)m->virtio_queue_num * 2ull);
    uint64_t align = m->virtio_queue_align == 0 ? 4096ull : (uint64_t)m->virtio_queue_align;
    return virtio_align_up(avail_base + avail_bytes, align);
}

static inline uint64_t virtio_queue_desc_addr(MemState* m) {
    if (m->virtio_queue_desc != 0ull) return m->virtio_queue_desc;
    if (m->virtio_queue_pfn != 0u) return virtio_legacy_queue_desc(m);
    return 0ull;
}

static inline uint64_t virtio_queue_driver_addr(MemState* m) {
    if (m->virtio_queue_driver != 0ull) return m->virtio_queue_driver;
    if (m->virtio_queue_pfn != 0u) return virtio_legacy_queue_driver(m);
    return 0ull;
}

static inline uint64_t virtio_queue_device_addr(MemState* m) {
    if (m->virtio_queue_device != 0ull) return m->virtio_queue_device;
    if (m->virtio_queue_pfn != 0u) return virtio_legacy_queue_device(m);
    return 0ull;
}

static inline uint8_t virtio_mem_read_u8(MemState* m, uint64_t addr) {
    return m->data_mem[((uint32_t)addr) & m->mem_mask];
}

static inline void virtio_mem_write_u8(MemState* m, uint64_t addr, uint8_t value) {
    uint32_t idx = ((uint32_t)addr) & m->mem_mask;
    m->data_mem[idx] = value;
    m->inst_mem[idx] = value;
}

static inline uint16_t virtio_mem_read_u16(MemState* m, uint64_t addr) {
    uint16_t lo = virtio_mem_read_u8(m, addr);
    uint16_t hi = virtio_mem_read_u8(m, addr + 1ull);
    return (uint16_t)((hi << 8) | lo);
}

static inline void virtio_mem_write_u16(MemState* m, uint64_t addr, uint16_t value) {
    virtio_mem_write_u8(m, addr, (uint8_t)(value & 0xFFu));
    virtio_mem_write_u8(m, addr + 1ull, (uint8_t)((value >> 8) & 0xFFu));
}

static inline uint32_t virtio_mem_read_u32(MemState* m, uint64_t addr) {
    uint32_t b0 = virtio_mem_read_u8(m, addr);
    uint32_t b1 = virtio_mem_read_u8(m, addr + 1ull);
    uint32_t b2 = virtio_mem_read_u8(m, addr + 2ull);
    uint32_t b3 = virtio_mem_read_u8(m, addr + 3ull);
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

static inline void virtio_mem_write_u32(MemState* m, uint64_t addr, uint32_t value) {
    virtio_mem_write_u8(m, addr, (uint8_t)(value & 0xFFu));
    virtio_mem_write_u8(m, addr + 1ull, (uint8_t)((value >> 8) & 0xFFu));
    virtio_mem_write_u8(m, addr + 2ull, (uint8_t)((value >> 16) & 0xFFu));
    virtio_mem_write_u8(m, addr + 3ull, (uint8_t)((value >> 24) & 0xFFu));
}

static inline uint64_t virtio_mem_read_u64(MemState* m, uint64_t addr) {
    uint64_t lo = virtio_mem_read_u32(m, addr);
    uint64_t hi = virtio_mem_read_u32(m, addr + 4ull);
    return lo | (hi << 32);
}

static int virtio_queue_operational(MemState* m) {
    int modern_ready = m->virtio_queue_ready == 1u &&
                       m->virtio_queue_desc != 0ull &&
                       m->virtio_queue_driver != 0ull &&
                       m->virtio_queue_device != 0ull;
    int legacy_ready = m->virtio_queue_pfn != 0u;
    return m->virtio_queue_sel == 0u &&
           m->virtio_queue_num > 0u &&
           (m->virtio_status & VIRTIO_STATUS_DRIVER_OK) != 0u &&
           (modern_ready || legacy_ready);
}

static uint32_t virtio_read_register(MemState* m, uint32_t addr) {
    switch (addr) {
    case VIRTIO_MAGIC_VALUE: return VIRTIO_MAGIC_CONST;
    case VIRTIO_VERSION: return 1u;
    case VIRTIO_DEVICE_ID: return 2u;
    case VIRTIO_VENDOR_ID_ADDR: return VIRTIO_VENDOR_CONST;
    case VIRTIO_DEVICE_FEATURES: return virtio_device_features_for_sel(m, m->virtio_device_features_sel);
    case VIRTIO_DEVICE_FEATURES_SEL: return m->virtio_device_features_sel;
    case VIRTIO_DRIVER_FEATURES:
        return m->virtio_driver_features_sel == 0u ? m->virtio_driver_features_0 : m->virtio_driver_features_1;
    case VIRTIO_DRIVER_FEATURES_SEL: return m->virtio_driver_features_sel;
    case VIRTIO_GUEST_PAGE_SIZE: return m->virtio_guest_page_size;
    case VIRTIO_QUEUE_SEL: return m->virtio_queue_sel;
    case VIRTIO_QUEUE_NUM_MAX_ADDR: return m->virtio_queue_sel == 0u ? VIRTIO_QUEUE_NUM_MAX : 0u;
    case VIRTIO_QUEUE_NUM: return m->virtio_queue_sel == 0u ? (uint32_t)m->virtio_queue_num : 0u;
    case VIRTIO_QUEUE_ALIGN: return m->virtio_queue_align;
    case VIRTIO_QUEUE_PFN: return m->virtio_queue_pfn;
    case VIRTIO_QUEUE_READY: return m->virtio_queue_sel == 0u ? m->virtio_queue_ready : 0u;
    case VIRTIO_INTERRUPT_STATUS: return m->virtio_interrupt_status & 0x3u;
    case VIRTIO_STATUS: return m->virtio_status & 0xFFu;
    case VIRTIO_QUEUE_DESC_LOW: return (uint32_t)m->virtio_queue_desc;
    case VIRTIO_QUEUE_DESC_HIGH: return (uint32_t)(m->virtio_queue_desc >> 32);
    case VIRTIO_QUEUE_DRIVER_LOW: return (uint32_t)m->virtio_queue_driver;
    case VIRTIO_QUEUE_DRIVER_HIGH: return (uint32_t)(m->virtio_queue_driver >> 32);
    case VIRTIO_QUEUE_DEVICE_LOW: return (uint32_t)m->virtio_queue_device;
    case VIRTIO_QUEUE_DEVICE_HIGH: return (uint32_t)(m->virtio_queue_device >> 32);
    case VIRTIO_CONFIG_GENERATION: return 0u;
    case VIRTIO_CONFIG_CAPACITY_LOW: return (uint32_t)virtio_capacity_sectors(m);
    case VIRTIO_CONFIG_CAPACITY_HIGH: return (uint32_t)(virtio_capacity_sectors(m) >> 32);
    default: return 0u;
    }
}

static void virtio_write_register(MemState* m, uint32_t addr, uint32_t value) {
    switch (addr) {
    case VIRTIO_DEVICE_FEATURES_SEL:
        m->virtio_device_features_sel = value & 0x1u;
        break;
    case VIRTIO_DRIVER_FEATURES_SEL:
        m->virtio_driver_features_sel = value & 0x1u;
        break;
    case VIRTIO_DRIVER_FEATURES:
        if (m->virtio_driver_features_sel == 0u) m->virtio_driver_features_0 = value;
        else m->virtio_driver_features_1 = value;
        break;
    case VIRTIO_GUEST_PAGE_SIZE:
        m->virtio_guest_page_size = value;
        break;
    case VIRTIO_QUEUE_SEL:
        m->virtio_queue_sel = value;
        if (m->virtio_queue_sel != 0u) m->virtio_last_avail_idx = 0u;
        break;
    case VIRTIO_QUEUE_NUM:
        if (m->virtio_queue_sel == 0u) {
            uint16_t num = (uint16_t)(value & 0xFFFFu);
            if (num < 1u) num = 1u;
            if (num > VIRTIO_QUEUE_NUM_MAX) num = VIRTIO_QUEUE_NUM_MAX;
            m->virtio_queue_num = num;
        } else {
            m->virtio_queue_num = 0u;
        }
        break;
    case VIRTIO_QUEUE_ALIGN:
        m->virtio_queue_align = value;
        break;
    case VIRTIO_QUEUE_PFN:
        m->virtio_queue_pfn = value;
        break;
    case VIRTIO_QUEUE_READY:
        m->virtio_queue_ready = m->virtio_queue_sel == 0u ? (value & 0x1u) : 0u;
        if (m->virtio_queue_ready == 0u) m->virtio_last_avail_idx = 0u;
        break;
    case VIRTIO_QUEUE_NOTIFY:
        if ((value & 0xFFFFu) == 0u) m->virtio_notify_pending = 1u;
        break;
    case VIRTIO_INTERRUPT_ACK:
        m->virtio_interrupt_status &= ~(value & 0x3u);
        break;
    case VIRTIO_STATUS:
        if ((value & 0xFFu) == 0u) virtio_reset_state(m);
        else m->virtio_status = value & 0xFFu;
        break;
    case VIRTIO_QUEUE_DESC_LOW:
        m->virtio_queue_desc = (m->virtio_queue_desc & 0xFFFFFFFF00000000ull) | (uint64_t)value;
        break;
    case VIRTIO_QUEUE_DESC_HIGH:
        m->virtio_queue_desc = ((uint64_t)value << 32) | (m->virtio_queue_desc & 0xFFFFFFFFull);
        break;
    case VIRTIO_QUEUE_DRIVER_LOW:
        m->virtio_queue_driver = (m->virtio_queue_driver & 0xFFFFFFFF00000000ull) | (uint64_t)value;
        break;
    case VIRTIO_QUEUE_DRIVER_HIGH:
        m->virtio_queue_driver = ((uint64_t)value << 32) | (m->virtio_queue_driver & 0xFFFFFFFFull);
        break;
    case VIRTIO_QUEUE_DEVICE_LOW:
        m->virtio_queue_device = (m->virtio_queue_device & 0xFFFFFFFF00000000ull) | (uint64_t)value;
        break;
    case VIRTIO_QUEUE_DEVICE_HIGH:
        m->virtio_queue_device = ((uint64_t)value << 32) | (m->virtio_queue_device & 0xFFFFFFFFull);
        break;
    default:
        break;
    }
}

static int virtio_read_desc(MemState* m, uint16_t desc_idx, struct VirtioDesc* out) {
    if (!out) return 0;
    if (m->virtio_queue_num == 0u || desc_idx >= m->virtio_queue_num) return 0;
    uint64_t queue_desc = virtio_queue_desc_addr(m);
    if (queue_desc == 0ull) return 0;
    uint64_t base = queue_desc + ((uint64_t)desc_idx * 16ull);
    out->addr = virtio_mem_read_u64(m, base);
    out->len = virtio_mem_read_u32(m, base + 8ull);
    out->flags = virtio_mem_read_u16(m, base + 12ull);
    out->next = virtio_mem_read_u16(m, base + 14ull);
    return 1;
}

static int virtio_transfer_data(MemState* m, uint32_t req_type, uint64_t sector, uint64_t data_addr, uint32_t data_len) {
    uint64_t disk_offset = sector * VIRTIO_SECTOR_BYTES;
    if (disk_offset >= (uint64_t)m->disk_size) return 0;

    uint32_t len = data_len;
    switch (req_type) {
    case VIRTIO_REQ_T_IN:
        for (uint32_t idx = 0; idx < len; idx++) {
            uint64_t src64 = disk_offset + (uint64_t)idx;
            uint8_t byte = src64 < (uint64_t)m->disk_size ? m->disk[(uint32_t)src64] : 0u;
            virtio_mem_write_u8(m, data_addr + (uint64_t)idx, byte);
        }
        return 1;
    case VIRTIO_REQ_T_OUT:
        for (uint32_t idx = 0; idx < len; idx++) {
            uint64_t dst64 = disk_offset + (uint64_t)idx;
            if (dst64 >= (uint64_t)m->disk_size) break;
            m->disk[(uint32_t)dst64] = virtio_mem_read_u8(m, data_addr + (uint64_t)idx);
        }
        return 1;
    default:
        return 0;
    }
}

static void virtio_push_used(MemState* m, uint16_t head_idx, uint32_t used_len) {
    if (m->virtio_queue_num == 0u) return;
    uint64_t queue_device = virtio_queue_device_addr(m);
    if (queue_device == 0ull) return;
    uint16_t used_idx = virtio_mem_read_u16(m, queue_device + 2ull);
    uint64_t slot = (uint64_t)(used_idx % m->virtio_queue_num);
    uint64_t elem_addr = queue_device + 4ull + (slot * 8ull);
    virtio_mem_write_u32(m, elem_addr, (uint32_t)head_idx);
    virtio_mem_write_u32(m, elem_addr + 4ull, used_len);
    virtio_mem_write_u16(m, queue_device + 2ull, (uint16_t)(used_idx + 1u));
}

static void virtio_process_one_request(MemState* m, uint16_t head_idx) {
    struct VirtioDesc d0, d1, d2;
    if (!virtio_read_desc(m, head_idx, &d0)) return;
    if ((d0.flags & VIRTIO_DESC_F_NEXT) == 0u) return;
    if (!virtio_read_desc(m, d0.next, &d1)) return;
    if ((d1.flags & VIRTIO_DESC_F_NEXT) == 0u) return;
    if (!virtio_read_desc(m, d1.next, &d2)) return;

    uint64_t req_addr = d0.addr;
    uint32_t req_type = virtio_mem_read_u32(m, req_addr);
    uint64_t sector = virtio_mem_read_u64(m, req_addr + 8ull);
    int success = virtio_transfer_data(m, req_type, sector, d1.addr, d1.len);
    virtio_mem_write_u8(m, d2.addr, success ? 0u : 1u);
    virtio_push_used(m, head_idx, success ? d1.len : 0u);
    m->virtio_interrupt_status |= VIRTIO_INTERRUPT_USED_BUFFER;
}

static int virtio_process_available(MemState* m) {
    if (m->virtio_queue_num == 0u) return 0;
    uint64_t queue_driver = virtio_queue_driver_addr(m);
    if (queue_driver == 0ull) return 0;

    int processed_any = 0;
    uint32_t guard = 0u;
    uint32_t max_guard = (uint32_t)m->virtio_queue_num * 4u;
    if (max_guard < 16u) max_guard = 16u;

    uint16_t avail_idx = virtio_mem_read_u16(m, queue_driver + 2ull);
    while (m->virtio_last_avail_idx != avail_idx && guard < max_guard) {
        uint64_t ring_slot = (uint64_t)(m->virtio_last_avail_idx % m->virtio_queue_num);
        uint16_t head_idx = virtio_mem_read_u16(m, queue_driver + 4ull + (ring_slot * 2ull));
        virtio_process_one_request(m, head_idx);
        m->virtio_last_avail_idx = (uint16_t)(m->virtio_last_avail_idx + 1u);
        processed_any = 1;
        guard++;
        avail_idx = virtio_mem_read_u16(m, queue_driver + 2ull);
    }
    return processed_any;
}

static void virtio_service_queues(MemState* m) {
    if (!m->virtio_notify_pending) {
        m->virtio_irq = virtio_irq_asserted(m);
        return;
    }
    m->virtio_notify_pending = 0;
    if (!virtio_queue_operational(m)) {
        m->virtio_irq = virtio_irq_asserted(m);
        return;
    }
    virtio_process_available(m);
    m->virtio_irq = virtio_irq_asserted(m);
}

static inline void plic_clear_pending(MemState* m, uint32_t id) {
    if (id == 1u) m->plic_pending1 = 0u;
    if (id == 10u) m->plic_pending10 = 0u;
}

static inline uint32_t plic_select_claim_id(MemState* m) {
    if (m->plic_in_service_id != 0u) return 0u;
    int source1 = m->plic_pending1 == 1u && m->plic_enable1 == 1u && m->plic_priority1 > m->plic_threshold;
    int source10 = m->plic_pending10 == 1u && m->plic_enable10 == 1u && m->plic_priority10 > m->plic_threshold;
    if (!source1 && !source10) return 0u;
    if (source1 && !source10) return 1u;
    if (source10 && !source1) return 10u;
    return (m->plic_priority10 > m->plic_priority1) ? 10u : 1u;
}

static inline void plic_latch_sources(MemState* m, uint8_t source1, uint8_t source10) {
    // Match IR runner PLIC gateway behavior: edge-gated pending latch
    // with one outstanding notification per source while in-service.
    if (source1 && !m->plic_prev_source1 && m->plic_pending1 == 0u && m->plic_in_service_id != 1u) {
        m->plic_pending1 = 1u;
    }
    if (source10 && !m->plic_prev_source10 && m->plic_pending10 == 0u && m->plic_in_service_id != 10u) {
        m->plic_pending10 = 1u;
    }
    m->plic_prev_source1 = source1 ? 1u : 0u;
    m->plic_prev_source10 = source10 ? 1u : 0u;
}

static inline void plic_refresh_irq_external(MemState* m) {
    m->irq_external = plic_select_claim_id(m) != 0u ? 1u : 0u;
}

static uint32_t handle_plic_read(MemState* m, uint32_t addr, uint32_t funct3) {
    if (funct3 != FUNCT3_WORD) return 0u;
    uint32_t claim_id = plic_select_claim_id(m);
    switch (addr) {
    case PLIC_PRIORITY_1: return m->plic_priority1;
    case PLIC_PRIORITY_10: return m->plic_priority10;
    case PLIC_PENDING: return (m->plic_pending1 << 1) | (m->plic_pending10 << 10);
    case PLIC_ENABLE:
    case PLIC_SENABLE:
        return (m->plic_enable1 << 1) | (m->plic_enable10 << 10);
    case PLIC_THRESHOLD:
    case PLIC_STHRESHOLD:
        return m->plic_threshold;
    case PLIC_CLAIM_COMPLETE:
    case PLIC_SCLAIM_COMPLETE:
        return claim_id;
    default:
        return 0u;
    }
}

static void handle_plic_read_commit(MemState* m, uint32_t addr, uint32_t funct3) {
    if (funct3 != FUNCT3_WORD) return;
    if (addr != PLIC_CLAIM_COMPLETE && addr != PLIC_SCLAIM_COMPLETE) return;

    uint32_t claim_id = plic_select_claim_id(m);
    if (claim_id != 0u) {
        plic_clear_pending(m, claim_id);
        m->plic_in_service_id = claim_id;
        if (claim_id == 1u) {
            m->virtio_interrupt_status &= ~VIRTIO_INTERRUPT_USED_BUFFER;
            m->virtio_irq = virtio_irq_asserted(m);
        }
    }
    plic_refresh_irq_external(m);
}

static void handle_plic_write(MemState* m, uint32_t addr, uint32_t value, uint32_t funct3) {
    if (funct3 != FUNCT3_WORD) return;
    switch (addr) {
    case PLIC_PRIORITY_1:
        m->plic_priority1 = value & 0x7u;
        break;
    case PLIC_PRIORITY_10:
        m->plic_priority10 = value & 0x7u;
        break;
    case PLIC_ENABLE:
    case PLIC_SENABLE:
        m->plic_enable1 = (value >> 1) & 0x1u;
        m->plic_enable10 = (value >> 10) & 0x1u;
        break;
    case PLIC_THRESHOLD:
    case PLIC_STHRESHOLD:
        m->plic_threshold = value & 0x7u;
        break;
    case PLIC_CLAIM_COMPLETE:
    case PLIC_SCLAIM_COMPLETE: {
        uint32_t complete_id = value & 0x3FFu;
        if (complete_id == m->plic_in_service_id) {
            m->plic_in_service_id = 0u;
            if (complete_id == 1u) m->plic_prev_source1 = 0u;
            if (complete_id == 10u) m->plic_prev_source10 = 0u;
        }
        break;
    }
    default:
        break;
    }
    plic_refresh_irq_external(m);
}

static uint32_t handle_virtio_read(MemState* m, uint32_t addr, uint32_t funct3) {
    if (funct3 != FUNCT3_WORD) return 0u;
    m->virtio_irq = virtio_irq_asserted(m);
    return virtio_read_register(m, addr);
}

static void handle_virtio_write(MemState* m, uint32_t addr, uint32_t value, uint32_t funct3) {
    if (funct3 != FUNCT3_WORD) return;
    virtio_write_register(m, addr, value);
    m->virtio_irq = virtio_irq_asserted(m);
}

static uint32_t handle_mmio_read(MemState* m, uint32_t addr, uint32_t funct3) {
    if (is_clint(addr)) return handle_clint_read(m, addr);
    if (is_uart(addr)) return handle_uart_read(m, addr, funct3);
    if (is_plic(addr)) return handle_plic_read(m, addr, funct3);
    if (is_virtio(addr)) return handle_virtio_read(m, addr, funct3);
    return 0u;
}

static void handle_mmio_write(MemState* m, uint32_t addr, uint32_t val, uint32_t funct3) {
    if (is_clint(addr)) {
        handle_clint_write(m, addr, val);
        return;
    }
    if (is_uart(addr)) {
        handle_uart_write(m, addr, val, funct3);
        return;
    }
    if (is_plic(addr)) {
        handle_plic_write(m, addr, val, funct3);
        return;
    }
    if (is_virtio(addr)) {
        handle_virtio_write(m, addr, val, funct3);
    }
}
