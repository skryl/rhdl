# frozen_string_literal: true

module RHDL
  module Examples
    module SPARC64
      module Integration
        REQUESTER_TAG_SHIFT = 59
        PHYSICAL_ADDR_MASK = (1 << REQUESTER_TAG_SHIFT) - 1
        FLASH_BOOT_BASE = 0x3_FFFF_C000
        # W1 exposes PO_RESET_PC (48'hFFFFF0000020) on a 40-bit physical bus.
        POWER_ON_PROM_BASE = 0xFF_F000_0000
        BOOT_PROM_ALIAS_BASE = 0x0000_8000
        PROGRAM_BASE = 0x0001_0000
        STACK_TOP = 0x0002_0000
        MAILBOX_STATUS = 0x0000_0000_0000_1000
        MAILBOX_VALUE = 0x0000_0000_0000_1008
        PROGRAM_ENTRY_LOCK_ADDR = 0x0000_0000_0000_1010
        ENTRY_OWNER_ASR26 = 0x1020
        PARKED_ASR26 = 0x1028
        DUAL_CORE_SLOTS = 0x1040
        CONTROL_BLOCK_BYTES = 0x1080 - MAILBOX_STATUS
        SUCCESS_STATUS = 0x0000_0000_0000_0001
        FAILURE_STATUS = 0xFFFF_FFFF_FFFF_FFFF

        # The order here is also the public signal index order in the native
        # ABI. Both HDL wrappers expose the same bus including its inputs.
        INPUT_SIGNAL_WIDTHS = {
          'sys_clock_i' => 1,
          'sys_reset_i' => 1,
          'eth_irq_i' => 1,
          'wbm_ack_i' => 1,
          'wbm_data_i' => 64
        }.freeze

        OUTPUT_SIGNAL_WIDTHS = {
          'wbm_cycle_o' => 1,
          'wbm_strobe_o' => 1,
          'wbm_we_o' => 1,
          'wbm_sel_o' => 8,
          'wbm_addr_o' => 64,
          'wbm_data_o' => 64
        }.freeze

        WishboneEvent = Struct.new(
          :cycle,
          :op,
          :addr,
          :sel,
          :write_data,
          :read_data,
          keyword_init: true
        )

        class << self
          def canonical_bus_addr(addr)
            addr.to_i & PHYSICAL_ADDR_MASK
          end

          def normalize_wishbone_trace(events)
            Array(events).map { |event| normalize_wishbone_event(event) }
          end

          def normalize_wishbone_event(event)
            if event.respond_to?(:to_h)
              data = event.to_h
              return WishboneEvent.new(
                cycle: value_for(data, :cycle),
                op: value_for(data, :op),
                addr: canonical_bus_addr(value_for(data, :addr)),
                sel: value_for(data, :sel),
                write_data: value_for(data, :write_data),
                read_data: value_for(data, :read_data)
              )
            end

            raise ArgumentError, "Unsupported SPARC64 Wishbone event payload: #{event.inspect}"
          end

          private

          def value_for(data, key)
            data[key] || data[key.to_s]
          end
        end
      end
    end
  end
end
