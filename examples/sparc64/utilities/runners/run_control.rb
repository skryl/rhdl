# frozen_string_literal: true

require_relative '../integration/constants'

module RHDL
  module Examples
    module SPARC64
      # Both the HDL and native runners count completed clocks. Batching
      # changes the number of host calls without changing the final ACK.
      module RunControl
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

        # The dual bridge wakes core 0. A later contender branches to the
        # parking loop on a nonzero LDSTUB result. At the Wishbone boundary
        # we can observe the lock transaction, not individual core PCs.
        def single_entry_claim?(trace, handoff)
          return false unless handoff

          read = nil
          claimed = false
          trace.each do |event|
            next unless event.addr == Integration::PROGRAM_ENTRY_LOCK_ADDR && (event.sel.to_i & 0x80).positive?

            return false if event.cycle < handoff.cycle
            if event.op == :read
              read = event.read_data
            elsif event.op == :write
              return false unless read && (event.write_data.to_i >> 56) == 0xff
              if (read >> 56).zero?
                return false if claimed

                claimed = true
              end
              read = nil
            end
          end
          claimed
        end

        def completion_result(timeout: false, faults: nil)
          trace = wishbone_trace
          faults ||= unmapped_accesses
          handoff = trace.find do |event|
            event.op == :read && event.addr == Integration::PROGRAM_BASE
          end
          {
            completed: completed?,
            timeout: timeout,
            cycles: clock_count,
            boot_handoff_seen: !handoff.nil?,
            secondary_core_parked: faults.empty? && single_entry_claim?(trace, handoff),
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
