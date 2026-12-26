# frozen_string_literal: true

require 'rhdl/support/concern'

module RHDL
  module Sim
    # Base class for all HDL components with simulation support
    #
    # Components are defined using class-level declarations:
    # - input/output: Define I/O ports
    # - wire: Define internal wires (signals)
    # - instance: Instantiate sub-components
    # - port: Connect signals to sub-component ports
    # - behavior: Define combinational logic
    #
    # @example Simple combinational component
    #   class MyAnd < Component
    #     input :a
    #     input :b
    #     output :y
    #
    #     behavior do
    #       y <= a & b
    #     end
    #   end
    #
    # @example Hierarchical component with sub-components
    #   class MyDatapath < Component
    #     input :a, width: 8
    #     input :b, width: 8
    #     output :result, width: 8
    #
    #     wire :alu_out, width: 8
    #
    #     instance :alu, ALU, width: 8
    #     instance :reg, Register, width: 8
    #
    #     port :a => [:alu, :a]
    #     port :b => [:alu, :b]
    #     port [:alu, :result] => :alu_out
    #     port :alu_out => [:reg, :d]
    #     port [:reg, :q] => :result
    #   end
    #
    class Component
      # Include DSL modules for defining component structure
      include RHDL::DSL::Ports
      include RHDL::DSL::Structure
      include RHDL::DSL::Vec
      include RHDL::DSL::Bundle
      include RHDL::DSL::Codegen

      attr_reader :name, :inputs, :outputs, :internal_signals

      class << self
        def inherited(subclass)
          super
        end

        # Check if behavior block is defined
        def behavior_defined?
          instance_variable_defined?(:@_behavior_block) && @_behavior_block
        end

        def _behavior_block
          @_behavior_block
        end

        # Define a behavior block for unified simulation and synthesis
        #
        # @example Basic combinational logic
        #   class MyAnd < Component
        #     input :a
        #     input :b
        #     output :y
        #
        #     behavior do
        #       y <= a & b
        #     end
        #   end
        #
        def behavior(**options, &block)
          @_behavior_block = BehaviorBlockDef.new(block, **options)
        end

        # Simple value object to hold behavior block definition
        class BehaviorBlockDef
          attr_reader :block, :options

          def initialize(block, **options)
            @block = block
            @options = options
          end
        end

        # Connect an output of one component to an input of another
        def connect(source_wire, dest_wire)
          source_wire.on_change { |val| dest_wire.set(val) }
          dest_wire.set(source_wire.value)
          dest_wire.driver = source_wire
          source_wire.add_sink(dest_wire)
        end
      end

      def initialize(name = nil, **kwargs)
        @name = name || self.class.name.split('::').last.downcase
        @inputs = {}
        @outputs = {}
        @internal_signals = {}
        @subcomponents = {}
        @propagation_delay = 0
        @local_dependency_graph = nil
        setup_parameters(kwargs)
        setup_ports_from_class_defs
        setup_ports
        setup_vecs_from_class_defs
        setup_bundles_from_class_defs
        setup_structure_instances
      end

      # Override in subclasses to define ports
      def setup_ports
      end

      # Build dependency graph for sub-components
      def setup_local_dependency_graph
        return if @subcomponents.empty?

        @local_dependency_graph = DependencyGraph.new

        # Register all sub-components
        @subcomponents.each_value do |component|
          @local_dependency_graph.register(component)
        end

        # Build the graph
        @local_dependency_graph.build

        # Direct instance-to-instance connections can change without touching
        # a parent wire. Track them too when testing for a stable hierarchy.
        @sibling_wires = self.class._connection_defs.filter_map do |connection|
          resolve_wire(connection[:source]) if connection[:source].is_a?(Array) && connection[:dest].is_a?(Array)
        end.uniq
      end

      def input(name, width: 1)
        wire = Wire.new("#{@name}.#{name}", width: width)
        @inputs[name] = wire
        wire.on_change do |_|
          next if self.class.respond_to?(:sequential_defined?) && self.class.sequential_defined?
          next if respond_to?(:memory_clocks) && !memory_clocks.empty?
          next if @subcomponents && !@subcomponents.empty?

          propagate
        end
        wire
      end

      def output(name, width: 1)
        wire = Wire.new("#{@name}.#{name}", width: width)
        @outputs[name] = wire
        wire
      end

      def signal(name, width: 1)
        wire = Wire.new("#{@name}.#{name}", width: width)
        @internal_signals[name] = wire
        wire
      end

      def add_subcomponent(name, component)
        @subcomponents[name] = component
        component
      end

      # Main simulation method - compute outputs from inputs
      # Override in subclasses, or use a behavior block
      def propagate
        # If we have sub-components, propagate them using two-phase semantics
        if @local_dependency_graph && !@subcomponents.empty?
          propagate_subcomponents
        elsif self.class.behavior_defined?
          # No subcomponents, just execute behavior
          execute_behavior
        end
      end

      # Settle combinational paths, sample every pending register and
      # RAM port, then publish all updates before settling again. A parent
      # and its children must see each other's values from before the edge.
      def propagate_subcomponents
        max_iterations = 100

        stabilize_component_hierarchy(self, max_iterations: max_iterations)

        rising_edges = []
        collect_component_rising_edges(self, rising_edges)
        # Sampling only queues updates, including asynchronous resets.
        # Without any pending updates the first settle is still valid.
        return if rising_edges.empty?

        rising_edges.each(&:update_outputs)

        stabilize_component_hierarchy(self, max_iterations: max_iterations)
      end

      def sequential_component_node?(component)
        return true if component.respond_to?(:memory_clocks) && !component.memory_clocks.empty?

        component.respond_to?(:sample_inputs) &&
          component.class.respond_to?(:sequential_defined?) &&
          component.class.sequential_defined?
      end

      # A register and one or more memory ports may share a clock. Detect
      # that edge once per component, before any register or RAM is updated.
      def sample_clock_edges(clocks)
        @_prev_clk_by_name ||= {}
        rising = {}
        clocks.each do |clock|
          value = resolve_wire(clock)&.get || 0
          # An inverted clock can start high without having seen an edge.
          prior = @_prev_clk_by_name.fetch(clock) { @inputs.key?(clock) ? 0 : value }
          rising[clock] = true if prior == 0 && value == 1
          @_prev_clk_by_name[clock] = value
        end
        rising
      end

      def component_state_snapshot
        # Ports and wires have a fixed order throughout a settle pass.
        # Compare the values without building a composite key for every wire.
        wires = @outputs.values.concat(@internal_signals.values)
        wires.concat(@sibling_wires) if @sibling_wires
        wires.map!(&:get)
      end

      # Opt in for hierarchies whose combinational blocks depend only on
      # wires. Custom behavior can read external state, so leave it off by
      # default. Clock sampling and register updates always run separately.
      # A fixed DSL hierarchy can also reuse its expression trees. The
      # sampled input, register and memory values are always read anew.
      def cache_combinational_behavior!(static_expressions: false)
        @behavior_snapshots = {}.compare_by_identity
        if static_expressions
          @simulation_contexts = {}.compare_by_identity
          @subcomponents.each_value do |child|
            child.cache_combinational_behavior!(static_expressions: true)
          end
        end
        self
      end

      def simulation_context_for(definition)
        return yield unless @simulation_contexts

        @simulation_contexts[definition] ||= yield
      end

      def behavior_changed?(component)
        return true unless @behavior_snapshots
        return true unless component.class.respond_to?(:behavior_defined?) && component.class.behavior_defined?
        return true if component.respond_to?(:mem_read)

        # The block can read its own outputs and internal signals. Compare
        # the values from before evaluation so feedback still settles.
        values = component.inputs.values.concat(component.outputs.values)
        values.concat(component.internal_signals.values).map!(&:get)
        return false if @behavior_snapshots[component] == values

        @behavior_snapshots[component] = values
        true
      end

      def settle_behavior(component)
        component.settle_memory_outputs if component.respond_to?(:settle_memory_outputs)
        return unless component.class.respond_to?(:behavior_defined?) && component.class.behavior_defined?

        component.execute_behavior if behavior_changed?(component)
      end
      private :behavior_changed?, :settle_behavior

      def stabilize_component_hierarchy(component, max_iterations:)
        iterations = 0

        while iterations < max_iterations
          old_values = component.component_state_snapshot

          settle_behavior(component)

          component.instance_variable_get(:@subcomponents)&.each_value do |sub|
            if sub.instance_variable_get(:@subcomponents)&.any?
              stabilize_component_hierarchy(sub, max_iterations: max_iterations)
            elsif sequential_component_node?(sub)
              # Clocked leaves may also expose combinational outputs.
              settle_behavior(sub)
            elsif behavior_changed?(sub)
              sub.propagate
            end
          end

          settle_behavior(component)

          iterations += 1
          break if component.component_state_snapshot == old_values
        end
      end

      def collect_component_rising_edges(component, rising_edges)
        # A hierarchy can contain registers at every level, including the
        # root. Sample every level before publishing any new value.
        rising_edges << component if sequential_component_node?(component) && component.sample_inputs
        component.instance_variable_get(:@subcomponents)&.each_value do |sub|
          collect_component_rising_edges(sub, rising_edges)
        end
      end

      # Execute the behavior block for simulation
      def execute_behavior
        return unless self.class._behavior_block

        block = self.class._behavior_block
        ctx = simulation_context_for(BehaviorContext) { BehaviorContext.new(self) }
        ctx.evaluate(&block.block)
      end

      # Get input value by name
      def in_val(name)
        @inputs[name]&.get || 0
      end

      # Set output or internal signal value by name
      def out_set(name, val)
        if @outputs[name]
          @outputs[name].set(val)
        elsif @internal_signals && @internal_signals[name]
          @internal_signals[name].set(val)
        end
      end

      # Convenience method to set an input
      def set_input(name, value)
        @inputs[name]&.set(value)
      end

      # Convenience method to get an output
      def get_output(name)
        @outputs[name]&.get
      end

      def inspect
        ins = @inputs.map { |k, v| "#{k}=#{v.get}" }.join(', ')
        outs = @outputs.map { |k, v| "#{k}=#{v.get}" }.join(', ')
        "#<#{self.class.name} #{@name} in:(#{ins}) out:(#{outs})>"
      end
    end
  end
end
