# frozen_string_literal: true

module RHDL
  module Sim
    module Native
      module HeadlessTrace
        TRACE_METHODS = %i[
          trace_start
          trace_start_streaming
          trace_stop
          trace_enabled?
          trace_capture
          trace_add_signal
          trace_add_signals_matching
          trace_all_signals
          trace_clear_signals
          trace_to_vcd
          trace_take_live_vcd
          trace_save_vcd
          trace_clear
          trace_change_count
          trace_signal_count
          trace_set_timescale
          trace_set_module_name
        ].freeze

        # Tracing, inspecting the simulator and closing the headless session
        # must all refer to the same runtime. Some runners own extra handles.
        def sim
          backend = headless_backend
          backend.sim if backend.respond_to?(:sim)
        end

        def close
          backend = headless_backend
          return backend.close if backend.respond_to?(:close)

          runtime = sim
          return false unless runtime.respond_to?(:close)

          runtime.close
        end

        def trace_supported?
          delegate = trace_delegate
          return false unless delegate

          return delegate.trace_supported? if delegate.respond_to?(:trace_supported?)

          TRACE_METHODS.all? { |name| delegate.respond_to?(name) }
        end

        TRACE_METHODS.each do |method_name|
          define_method(method_name) do |*args, &block|
            delegate = trace_delegate
            unless delegate
              raise RuntimeError, "#{self.class} does not support tracing for the active backend"
            end

            if method_name == :trace_enabled? && delegate.respond_to?(:trace_supported?) && !delegate.trace_supported?
              return false
            end

            unless delegate.respond_to?(method_name)
              raise RuntimeError, "#{self.class} does not support tracing for the active backend"
            end

            delegate.public_send(method_name, *args, &block)
          end
        end

        private

        def headless_backend
          @runner || @cpu
        end

        def trace_delegate
          backend = headless_backend
          return backend if trace_interface?(backend)

          runtime = sim
          runtime if trace_interface?(runtime)
        end

        def trace_interface?(candidate)
          candidate.respond_to?(:trace_supported?) || TRACE_METHODS.any? { |name| candidate.respond_to?(name) }
        end
      end
    end
  end
end
