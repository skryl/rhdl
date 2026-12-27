# frozen_string_literal: true

require_relative '../integration/constants'

module RHDL
  module Examples
    module SPARC64
      # Both the HDL and native runners count completed clocks. Batching
      # changes the number of host calls without changing the final ACK.
      module RunControl
        def load_images(boot_image:, program_image:)
          reset!
          load_boot_prom(boot_image)
          # A CPU reset preserves RAM. A new image starts with empty
          # mailboxes, entry lock, strand witnesses and reduction slots.
          load_memory("\x00".b * Integration::CONTROL_BLOCK_BYTES, base_addr: Integration::MAILBOX_STATUS)
          # The fast-boot startup fetches the low branch table via both aliases.
          load_memory(boot_image, base_addr: 0)
          load_memory(boot_image, base_addr: Integration::BOOT_PROM_ALIAS_BASE)
          load_memory(program_image, base_addr: Integration::PROGRAM_BASE)
          self
        end

        def run_cycles(n)
          execute_batch(n.to_i, until_mailbox: false)
        end

        def completed?
          mailbox_status != 0
        end

        def run_until_complete(max_cycles:, batch_cycles: 1_000)
          raise ArgumentError, 'batch_cycles must be positive' unless batch_cycles.to_i.positive?

          while clock_count < max_cycles.to_i && !completed?
            count = [batch_cycles.to_i, max_cycles.to_i - clock_count].min
            result = execute_batch(count, until_mailbox: true)
            raise 'SPARC64 runner made no progress' unless result && result.fetch(:cycles_run).positive?

            break if completed?
            faults = unmapped_accesses
            return completion_result(faults: faults) if faults.any?
          end

          completion_result(timeout: !completed?)
        end

        private

        def load_boot_prom(image)
          load_flash(image, base_addr: Integration::FLASH_BOOT_BASE)
          load_flash(image, base_addr: Integration::POWER_ON_PROM_BASE)
        end

        def execute_batch(count, until_mailbox:)
          raise ArgumentError, 'cycle count must be nonnegative' if count.negative?

          result = if until_mailbox && @sim.respond_to?(:runner_run_until_mailbox)
                     @sim.runner_run_until_mailbox(count)
                   else
                     @sim.runner_run_cycles(count)
                   end
          @clock_count += result.fetch(:cycles_run) if result
          result
        end

        # LDSTUB on the big-endian first byte is a read followed by a
        # byte write of 0xff. Keep each previous byte and the ACK cycle.
        def entry_lock_attempts(trace, handoff)
          return [] unless handoff

          lock = trace.select { |event| event.addr == Integration::PROGRAM_ENTRY_LOCK_ADDR }
          lock.each_slice(2).map do |read, write|
            return [] unless read.op == :read && write&.op == :write
            return [] unless read.cycle > handoff.cycle && write.cycle > read.cycle
            return [] unless (read.sel.to_i & 0x80).positive? && write.sel == 0x80
            return [] unless read.read_data && (write.write_data.to_i >> 56) == 0xff

            [read.read_data >> 56, write.cycle]
          end
        end

        # A lock claim by itself only proves that one strand ran. Require
        # the other LDSTUB and the actual ASR26 values stored by both paths.
        # IFU ASR26[13:10] is const_cpuid, [9:8] is tid and [0] is active.
        def secondary_core_parked?(trace, attempts)
          return false unless attempts.map(&:first) == [0, 0xff]

          witnesses = [Integration::ENTRY_OWNER_ASR26, Integration::PARKED_ASR26]
          strands = witnesses.each_with_index.map do |address, index|
            writes = trace.select { |event| event.op == :write && event.addr == address }
            return false unless writes.one? && writes.first.sel == 0xff
            return false unless writes.first.cycle > attempts[index].last

            writes.first.write_data.to_i & 0x3f01
          end
          strands == [0x001, 0x401]
        end

        def completion_result(timeout: false, faults: nil)
          trace = wishbone_trace
          faults ||= unmapped_accesses
          handoff = trace.find do |event|
            event.op == :read && event.addr == Integration::PROGRAM_BASE
          end
          attempts = entry_lock_attempts(trace, handoff)
          {
            completed: completed?,
            timeout: timeout,
            cycles: clock_count,
            boot_handoff_seen: !handoff.nil?,
            single_entry_claimed: attempts.first&.first == 0 && attempts.drop(1).all? { |old, _| old == 0xff },
            secondary_core_parked: faults.empty? && secondary_core_parked?(trace, attempts),
            mailbox_status: mailbox_status,
            mailbox_value: mailbox_value,
            unmapped_accesses: faults,
            wishbone_trace: trace
          }
        end
      end
    end
  end
end
