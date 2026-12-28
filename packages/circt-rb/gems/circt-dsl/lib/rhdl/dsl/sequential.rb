# Sequential Behavior DSL for synthesis
#
# This module extends the behavior DSL to support sequential logic patterns
# that can be synthesized to Verilog with proper clock domain handling.
#
# Example - D Flip-Flop:
#   class DFF < SequentialComponent
#     input :clk
#     input :rst
#     input :d
#     output :q
#
#     sequential clock: :clk, reset: :rst do
#       q <= d
#     end
#   end
#
# Example - Counter with case:
#   class Counter < SequentialComponent
#     input :clk
#     input :rst
#     input :mode, width: 2
#     output :count, width: 8
#
#     sequential clock: :clk, reset: :rst, reset_values: { count: 0 } do
#       count <= case_of(mode,
#         0 => count,           # Hold
#         1 => count + 1,       # Count up
#         2 => count - 1,       # Count down
#         default: 0            # Reset
#       )
#     end
#   end
#
# Example - ALU with case:
#   class ALU < SequentialComponent
#     input :clk
#     input :a, width: 8
#     input :b, width: 8
#     input :op, width: 4
#     output :result, width: 8
#
#     sequential clock: :clk do
#       result <= case_of(op,
#         0x00 => a + b,
#         0x01 => a - b,
#         0x02 => a & b,
#         0x03 => a | b,
#         0x04 => a ^ b,
#         0x05 => a << 1,
#         0x06 => a >> 1,
#         default: a
#       )
#     end
#   end

require 'rhdl/support/concern'

module RHDL
  module DSL
    module Sequential
      extend RHDL::Support::Concern

      class << self
        def active_low_reset_name?(name)
          reset_name = name.to_s
          reset_name == 'rstn' || reset_name == 'resetn' ||
            reset_name.end_with?('_n', '_l', '_rstn', '_resetn')
        end
      end

      # Share case evaluation and cache-aware lowering with combinational logic.
      class BehaviorCase < Behavior::BehaviorCaseSelect
        alias default_case default_val

        def initialize(selector, cases, default_case: nil, width: 8)
          choices = {}
          cases.each do |keys, value|
            Array(keys).each { |key| choices[key] = value }
          end
          super(selector, choices, default_val: default_case, width: width)
        end
      end

      # If-elsif-else chain for synthesis
      class BehaviorIfChain < Behavior::BehaviorExpr
        attr_reader :conditions, :branches, :else_branch

        def initialize(width: 8)
          @conditions = []
          @branches = []
          @else_branch = nil
          super(width: width)
        end

        def when_cond(condition, value)
          @expression = nil
          cond = condition.is_a?(Behavior::BehaviorExpr) ? condition : Behavior::BehaviorLiteral.new(condition)
          val = value.is_a?(Behavior::BehaviorExpr) ? value : Behavior::BehaviorLiteral.new(value, width: @width)
          @conditions << cond
          @branches << val
          self
        end

        def else_val(value)
          @expression = nil
          @else_branch = value.is_a?(Behavior::BehaviorExpr) ? value : Behavior::BehaviorLiteral.new(value, width: @width)
          self
        end

        # The first matching condition wins in simulation and synthesis.
        def expression
          @expression ||= begin
            result = @else_branch || Behavior::BehaviorLiteral.new(0, width: @width)
            (@conditions.length - 1).downto(0) do |i|
              result = Behavior::BehaviorConditional.new(
                @conditions[i], when_true: @branches[i], when_false: result, width: @width
              )
            end
            result
          end
        end

        def to_ir(cache = nil)
          expression.to_ir(cache)
        end
      end

      # Sequential block definition
      class SequentialBlock
        attr_reader :clock, :reset, :reset_kind, :reset_active_low, :reset_values, :block

        def initialize(clock:, reset: nil, reset_kind: :async, reset_values: {}, reset_active_low: nil, &block)
          raise ArgumentError, 'reset_kind must be :async or :sync' unless %i[async sync].include?(reset_kind)

          @clock = clock
          @reset = reset
          @reset_kind = reset_kind
          # mruby cannot reference a previous keyword in a default argument.
          @reset_active_low = reset_active_low.nil? ? Sequential.active_low_reset_name?(reset) : reset_active_low
          @reset_values = reset_values
          @block = block
        end

        # A symbolic reset value binds to a parameter of this instance.
        def resolved_reset_values(parameters)
          @reset_values.each_with_object({}) do |(name, value), resolved|
            resolved[name.to_sym] = value.is_a?(Symbol) ? parameters.fetch(value) : value
          end
        end
      end

      # These internal values are also loaded by the browser's minimal mruby
      # runtime, which has positional Struct constructors.
      SequentialAssign = Struct.new(:target, :expr, :origin)
      SequentialIR = Struct.new(:clock, :reset, :reset_values, :assignments, :reset_active_low, :reset_kind)

      # All clocked blocks share one set of signal names and resolved widths
      # per elaboration. Each block gets its own assignment context and locals.
      class SynthesisSignals
        attr_reader :readers

        def initialize(component, parameters)
          @definitions = {}
          Behavior::BehaviorContext.each_signal(component, parameters) do |name, width, writable|
            @definitions[name] = [width, writable]
          end

          @readers = Module.new
          @definitions.each_key { |name| @readers.define_method(name) { @proxies[name] } }
        end

        def bind(context)
          BlockProxies.new(@definitions, context)
        end

        class BlockProxies
          def initialize(definitions, context)
            @definitions = definitions
            @context = context
            @bound = {}
          end

          def key?(name)
            @definitions.key?(name)
          end

          def [](name)
            @bound[name] ||= begin
              width, writable = @definitions.fetch(name) { return nil }
              @context.build_proxy(name, width, writable)
            end
          end
        end
      end

      # Context for sequential evaluation
      class SequentialContext < Behavior::BehaviorContext
        attr_reader :registers

        def initialize(component_class, clock:, reset: nil, reset_kind: :async, reset_values: {}, parameters: {},
                       reset_active_low: nil)
          super(component_class, parameters: parameters)
          @clock = clock
          @reset = reset
          @reset_kind = reset_kind
          @reset_active_low = reset_active_low.nil? ? Sequential.active_low_reset_name?(reset) : reset_active_low
          @reset_values = reset_values
          @registers = {}
        end

        def compute_custom_value(expr)
          return super unless expr.is_a?(BehaviorIfChain)

          mask_value(compute_value(expr.expression), expr.width)
        end
        private :compute_custom_value

        # Override to use SequentialEvaluator instead of BehaviorEvaluator
        # IMPORTANT: Uses non-blocking assignment semantics where all RHS values
        # are computed using OLD state values before any updates occur.
        def evaluate_for_simulation(input_values, &block)
          prepare_simulation(input_values, SequentialEvaluator, &block)

          # Non-blocking assignment semantics: compute ALL values first using
          # only input_values (old state), then store all results at once.
          # This prevents earlier assignments from affecting later ones.
          computed_values = {}
          @assignments.each do |assignment|
            target_name = assignment.target.name
            # compute_value will only see @input_values since @output_values is empty
            value = compute_value(assignment.expr)
            computed_values[target_name] = mask_value(value, assignment.target.width)
          end

          # Now store all computed values
          @output_values = computed_values
          @output_values
        end

        # For synthesis: generate always @(posedge clk) block IR
        def to_sequential_ir(signals: nil, &block)
          synthesis_mode!
          if signals
            @proxies = signals.bind(self)
            evaluator = SequentialEvaluator.new(self, @proxies, readers: signals.readers)
          else
            evaluator = SequentialEvaluator.new(self, create_proxies)
          end
          evaluator.evaluate(&block)
          ir_cache = {}

          assignments = @assignments.map do |a|
            SequentialAssign.new(a.target.name, a.expr.to_ir(ir_cache), a.origin)
          end
          SequentialIR.new(@clock, @reset, @reset_values, assignments, @reset_active_low, @reset_kind)
        end
      end

      # Evaluator with case_of support
      class SequentialEvaluator < Behavior::BehaviorEvaluator
        # Case expression helper
        # @example
        #   result <= case_of(op,
        #     0 => a + b,
        #     1 => a - b,
        #     default: a
        #   )
        def case_of(selector, cases_hash)
          default_val = cases_hash[:default]
          cases_hash = cases_hash.except(:default)

          # Determine width from first case value
          first_val = cases_hash.values.first
          width = first_val.is_a?(Behavior::BehaviorExpr) ? first_val.width : 8

          BehaviorCase.new(selector, cases_hash, default_case: default_val, width: width)
        end

        # If-chain helper for complex conditionals
        # @example
        #   result <= if_chain(width: 8)
        #     .when_cond(a == 0, lit(0, width: 8))
        #     .when_cond(a < 10, a + 1)
        #     .else_val(a - 1)
        def if_chain(width: 8)
          BehaviorIfChain.new(width: width)
        end

        # Local variable for intermediate computation
        # In synthesis, these become wires
        # @param name [Symbol] The local variable name
        # @param expr [BehaviorExpr, Integer] The expression to assign
        # @param width [Integer] Optional width override
        def local(name, expr, width: nil)
          wrapped = if expr.is_a?(Behavior::BehaviorExpr)
            expr
          else
            Behavior::BehaviorLiteral.new(expr, width: width || 8)
          end
          wrapped = Behavior::BehaviorResize.new(wrapped, width: width) if width && wrapped.width != width
          # Store as a signal proxy for later reference
          @local_vars ||= {}
          @local_vars[name] = wrapped
          define_singleton_method(name) { @local_vars[name] }
          wrapped
        end
      end

      class_methods do
        # Define a sequential (clocked) behavior block
        #
        # @param clock [Symbol] The clock signal name
        # @param reset [Symbol, nil] Optional reset signal
        # @param reset_kind [Symbol] :async (default) or :sync to sample reset only on the rising edge
        # @param reset_active_low [Boolean] Override reset polarity inferred from the signal name
        # @param reset_values [Hash] Values to set on reset
        # @param initial_values [Hash] Explicit power-on values, independent of the reset input
        #
        # @example Simple register
        #   sequential clock: :clk do
        #     q <= d
        #   end
        #
        # @example With async reset
        #   sequential clock: :clk, reset: :rst, reset_values: { q: 0 } do
        #     q <= d
        #   end
        #
        def sequential(clock:, reset: nil, reset_kind: :async, reset_values: {}, initial_values: {},
                       reset_active_low: nil, &block)
          @_sequential_blocks ||= []
          @_sequential_blocks << SequentialBlock.new(
            clock: clock,
            reset: reset,
            reset_kind: reset_kind,
            reset_active_low: reset_active_low,
            reset_values: reset_values,
            &block
          )

          # Store reset values at class level for state initialization
          @_reset_values = _reset_values.merge(
            reset_values.each_with_object({}) { |(name, value), acc| acc[name.to_sym] = value }
          )

          @_initial_values = _initial_values.merge(initial_values.transform_keys(&:to_sym))

          # Define state initialization method
          define_method(:_init_seq_state) do
            return if @_seq_state
            @_derived_controls = self.class._sequential_blocks.any? do |seq_block|
              !@inputs.key?(seq_block.clock) || (seq_block.reset && !@inputs.key?(seq_block.reset))
            end
            @_clock_names = self.class._sequential_blocks.map(&:clock).compact.map(&:to_sym).uniq
            if respond_to?(:memory_clocks)
              @_clock_names |= memory_clocks
              @_decode_memory = !memory_clocks.empty? && self.class.behavior_defined?
            end
            parameters = parameter_values
            @_seq_resets = self.class._sequential_blocks.to_h do |seq_block|
              [seq_block, seq_block.resolved_reset_values(parameters)]
            end
            @_seq_state = @_seq_resets.values.reduce({}, :merge).merge(self.class._initial_values)
          end

          # Two-phase non-blocking assignment semantics (Verilog-style):
          # - sample_inputs: Called on ALL sequential components first, samples inputs
          # - update_outputs: Called on ALL sequential components after, updates outputs
          # This ensures all registers see the "old" values, not values updated by other registers

          # Override sample_inputs for two-phase propagation
          # Returns true if this is a rising edge (outputs will need updating)
          # Capture memory transactions and register inputs on the same edge.
          # The update phase publishes the results after every component samples.
          define_method(:sample_inputs) do
            _init_seq_state
            blocks = self.class._sequential_blocks
            return false if blocks.empty?

            rising_by_clock = sample_clock_edges(@_clock_names)
            memory_pending = respond_to?(:sample_memory_ports) && sample_memory_ports(rising_by_clock)
            @_pending_sequential_blocks = []

            blocks.each do |seq_block|
              needs_reset =
                if seq_block.reset
                  reset_value = resolve_wire(seq_block.reset)&.get || 0
                  if seq_block.reset_active_low
                    reset_value == 0
                  else
                    reset_value == 1
                  end
                else
                  false
                end

              clock_name = seq_block.clock.to_sym
              rising = rising_by_clock.fetch(clock_name, false)
              next unless rising || (needs_reset && seq_block.reset_kind == :async)

              @_pending_sequential_blocks << {
                block: seq_block,
                reset: needs_reset
              }
            end

            # On any rising edge, ONLY sample input values. Next state will be
            # computed in update_outputs using these sampled values.
            if rising_by_clock.any?
              # Sample ALL input wire values NOW, before any register updates
              @_sampled_inputs = {}
              @inputs.each do |name, wire|
                @_sampled_inputs[name] = wire.get
              end
              # Combinational outputs can guard state updates (for example
              # FIFO empty/full). State values take precedence during evaluation.
              @outputs.each do |name, wire|
                @_sampled_inputs[name] = wire.get
              end
              # Also sample internal signals (wires from subcomponents, etc.)
              @internal_signals.each do |name, wire|
                @_sampled_inputs[name] = wire.get
              end
            else
              @_sampled_inputs = nil
            end

            memory_pending || @_pending_sequential_blocks.any?
          end

          # Helper to set state value on outputs OR internal signals
          define_method(:_set_state_value) do |name, value|
            if @outputs[name]
              @outputs[name].set(value)
            elsif @internal_signals[name]
              @internal_signals[name].set(value)
            end
          end

          # Override update_outputs for two-phase propagation
          # Called AFTER all sequential components have sampled inputs
          define_method(:update_outputs) do
            _init_seq_state

            pending_blocks = Array(@_pending_sequential_blocks)
            if pending_blocks.any?
              next_state_updates = {}
              pending_blocks.each do |entry|
                seq_block = entry.fetch(:block)
                block_updates =
                  if entry[:reset]
                    @_seq_resets.fetch(seq_block)
                  else
                    self.class.evaluate_sequential_blocks_with_inputs(
                      component: self,
                      input_values: @_sampled_inputs || {},
                      sequential_blocks: [seq_block]
                    )
                  end

                block_updates.each do |name, value|
                  next_state_updates[name.to_sym] = value
                end
              end

              next_state_updates.each do |name, value|
                @_seq_state[name.to_sym] = value
              end
            end

            commit_memory_ports if respond_to?(:commit_memory_ports)
            @_pending_sequential_blocks = []
            @_sampled_inputs = nil

            # Output state values (to both outputs and internal signals)
            @_seq_state.each do |name, value|
              _set_state_value(name, value)
            end

            # Process memory async reads (combinational, uses current values)
            settle_memory_outputs if respond_to?(:settle_memory_outputs)

            # Execute behavior block (combinational logic based on current state)
            self.class.execute_behavior_for_simulation(self) if self.class.respond_to?(:behavior_defined?) && self.class.behavior_defined?
          end

          define_method(:propagate) do
            _init_seq_state
            # The hierarchy samples its root along with every descendant.
            return propagate_subcomponents if @_decode_memory || (@local_dependency_graph && !@subcomponents.empty?)

            if @_derived_controls && self.class.behavior_defined?
              # Hierarchies settle combinational logic before sampling. Do the
              # same for standalone components with derived clocks or resets.
              self.class.execute_behavior_for_simulation(self)
            end

            # Single-phase: sample and update together
            sample_inputs
            update_outputs
          end

          # Define read_reg for accessing internal state
          define_method(:read_reg) do |name|
            _init_seq_state
            @_seq_state[name]
          end

          # Define write_reg for modifying internal state (for test setup)
          define_method(:write_reg) do |name, value|
            _init_seq_state
            @_seq_state[name] = value
            out_set(name, value)
          end
        end

        def _initial_values
          @_initial_values || {}
        end

        def _reset_values
          @_reset_values || {}
        end

        def _sequential_blocks
          @_sequential_blocks || []
        end

        def _sequential_block
          _sequential_blocks.last
        end

        def sequential_defined?
          _sequential_blocks.any?
        end

        # Execute sequential block for simulation
        def execute_sequential_for_simulation(component)
          return unless sequential_defined?

          # Gather input values from current wire values
          input_values = {}
          component.inputs.each do |name, wire|
            input_values[name] = wire.get
          end

          execute_sequential_with_inputs(component, input_values)
        end

        # Execute sequential block with pre-sampled input values
        # This is used for two-phase propagation where inputs were sampled earlier
        def execute_sequential_with_sampled_inputs(component, sampled_inputs)
          return unless sequential_defined?

          execute_sequential_with_inputs(component, sampled_inputs)
        end

        # Internal: execute sequential block with given input values
        def execute_sequential_with_inputs(component, input_values)
          return unless sequential_defined?

          outputs = evaluate_sequential_blocks_with_inputs(
            component: component,
            input_values: input_values,
            sequential_blocks: _sequential_blocks
          )

          outputs.each do |name, value|
            component.instance_variable_get(:@_seq_state)[name.to_sym] = value
          end
          outputs
        end

        def evaluate_sequential_blocks_with_inputs(component:, input_values:, sequential_blocks:)
          return {} if Array(sequential_blocks).empty?

          Array(sequential_blocks).each_with_object({}) do |sequential_block, merged_outputs|
            block_outputs = evaluate_single_sequential_block_with_inputs(
              component: component,
              input_values: input_values,
              sequential_block: sequential_block
            )
            block_outputs.each do |name, value|
              merged_outputs[name.to_sym] = value
            end
          end
        end

        def evaluate_single_sequential_block_with_inputs(component:, input_values:, sequential_block:)
          # Also include current state values (for register feedback)
          component._init_seq_state
          eval_inputs = input_values.each_with_object({}) { |(name, value), acc| acc[name.to_sym] = value }
          component.instance_variable_get(:@_seq_state).each do |name, value|
            eval_inputs[name.to_sym] = value
          end

          context = component.simulation_context_for(sequential_block) do
            SequentialContext.new(
              self,
              clock: sequential_block.clock,
              reset: sequential_block.reset,
              reset_kind: sequential_block.reset_kind,
              reset_active_low: sequential_block.reset_active_low,
              reset_values: sequential_block.resolved_reset_values(component.parameter_values),
              parameters: component.parameter_values
            )
          end
          # Set component reference for memory access in mem_read_expr
          context.component = component
          context.evaluate_for_simulation(eval_inputs, &sequential_block.block)
        end

        # Execute sequential block for synthesis - returns IR
        def execute_sequential_for_synthesis(parameters: {})
          return nil unless sequential_defined?

          parameters = resolve_codegen_parameters(parameters) if parameters.empty? && !_parameter_defs.empty?
          blocks = _sequential_blocks
          signals = SynthesisSignals.new(self, parameters) if blocks.length > 1
          blocks.map do |sequential_block|
            context = SequentialContext.new(
              self,
              clock: sequential_block.clock,
              reset: sequential_block.reset,
              reset_kind: sequential_block.reset_kind,
              reset_active_low: sequential_block.reset_active_low,
              reset_values: sequential_block.resolved_reset_values(parameters),
              parameters: parameters
            )
            context.to_sequential_ir(signals: signals, &sequential_block.block)
          end
        end
      end
    end
  end
end
