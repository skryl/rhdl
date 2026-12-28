# frozen_string_literal: true

require 'json'
require 'tmpdir'
require 'spec_helper'
require 'rhdl/sim/native/ir/plan'

require_relative '../../../../examples/sparc64/utilities/runners/ir_runner'
require_relative '../../../../examples/sparc64/utilities/integration/import_loader'

RSpec.describe RHDL::Examples::SPARC64::IrRunner do
  # Use the same verified boundary as an imported component. The expression
  # fixtures below deliberately contain literals wider than the native word.
  def wide_component(&block)
    Class.new do
      define_singleton_method(:to_circt_design) do
        circt = RHDL::Codegen::CIRCT
        circt::Design.from_mlir(circt::MLIR.generate(instance_exec(&block)))
      end
    end
  end

  tagged_program_addr =
    RHDL::Examples::SPARC64::Integration::PROGRAM_BASE |
    (1 << RHDL::Examples::SPARC64::Integration::REQUESTER_TAG_SHIFT)

  let(:sim) do
    Class.new do
      attr_reader :rom_loads, :memory_loads, :memory_writes

      def initialize
        @memory = Hash.new(0)
        @signals = {}
        @runner_kind = :sparc64
        @clock = 0
        @rom_loads = []
        @memory_loads = []
        @memory_writes = []
      end

      def native?
        true
      end

      def simulator_type
        :ir_compile
      end

      def runner_kind
        @runner_kind
      end

      def reset
        @clock = 0
      end

      def runner_run_cycles(n)
        @clock += n
        { cycles_run: n }
      end

      def runner_load_rom(data, offset)
        bytes = data.is_a?(String) ? data.bytes : Array(data)
        @rom_loads << [offset, bytes]
        true
      end

      def runner_read_rom(offset, length)
        raise "unexpected ROM window" unless offset == 0xFF_F000_0000

        @rom_loads.last.last.take(length)
      end

      def runner_load_memory(data, offset, _is_rom)
        bytes = data.is_a?(String) ? data.bytes : Array(data)
        bytes.each_with_index { |byte, index| @memory[offset + index] = byte & 0xFF }
        @memory_loads << [offset, bytes]
        true
      end

      def runner_read_memory(offset, length, mapped:)
        raise "expected unmapped=false, got #{mapped.inspect}" unless mapped == false

        Array.new(length) { |index| @memory[offset + index] || 0 }
      end

      def runner_write_memory(offset, data, mapped:)
        raise "expected unmapped=false, got #{mapped.inspect}" unless mapped == false

        bytes = data.is_a?(String) ? data.bytes : Array(data)
        bytes.each_with_index { |byte, index| @memory[offset + index] = byte & 0xFF }
        @memory_writes << [offset, bytes]
        bytes.length
      end

      def has_signal?(name)
        @signals.key?(name.to_s)
      end

      def peek(name)
        @signals.fetch(name.to_s, 0)
      end

      def set_signal(name, value)
        @signals[name.to_s] = value
      end
    end.new
  end

  def encode_u64_be(value)
    8.times.map do |index|
      shift = (7 - index) * 8
      (value >> shift) & 0xFF
    end
  end

  it 'loads boot and program images through the native memory ABI' do
    runner = described_class.new(
      component_class: double('component'),
      sim_factory: -> { sim }
    )

    runner.load_images(boot_image: [0xAA, 0xBB], program_image: [0x11, 0x22, 0x33])

    expect(sim.rom_loads).to eq([[RHDL::Examples::SPARC64::Integration::FLASH_BOOT_BASE, [0xAA, 0xBB]]])
    expect(sim.memory_loads).to eq(
      [
        [0x1000, Array.new(0x80, 0)],
        [0, [0xAA, 0xBB]],
        [RHDL::Examples::SPARC64::Integration::BOOT_PROM_ALIAS_BASE, [0xAA, 0xBB]],
        [RHDL::Examples::SPARC64::Integration::PROGRAM_BASE, [0x11, 0x22, 0x33]]
      ]
    )
  end

  it 'rejects a stale native ROM map without loading a high offset into the dense ABI' do
    runner = described_class.new(component_class: double('component'), sim_factory: -> { sim })
    allow(sim).to receive(:runner_read_rom).and_return([0, 0])

    expect { runner.load_images(boot_image: [0xAA, 0xBB], program_image: [0]) }
      .to raise_error(/Rebuild the native IR extension/)
    expect(sim.rom_loads).to eq([[0x3_FFFF_C000, [0xAA, 0xBB]]])
  end

  it 'decodes mailbox values as big-endian 64-bit words' do
    runner = described_class.new(
      component_class: double('component'),
      sim_factory: -> { sim }
    )

    sim.runner_write_memory(
      RHDL::Examples::SPARC64::Integration::MAILBOX_STATUS,
      encode_u64_be(1),
      mapped: false
    )
    sim.runner_write_memory(
      RHDL::Examples::SPARC64::Integration::MAILBOX_VALUE,
      encode_u64_be(0xA0),
      mapped: false
    )

    expect(runner.mailbox_status).to eq(1)
    expect(runner.mailbox_value).to eq(0xA0)
  end

  it 'distinguishes a lone entry claimant from the other hardware strand entering the parking loop' do
    lock = RHDL::Examples::SPARC64::Integration::PROGRAM_ENTRY_LOCK_ADDR
    events = [{ cycle: 4, op: :read, addr: tagged_program_addr, sel: 0xff, read_data: 1 }]
    runner = described_class.new(
      component_class: double('component'),
      sim_factory: -> { sim },
      trace_reader: ->(_sim) { events },
      fault_reader: ->(_sim) { [] }
    )
    check = -> { runner.run_until_complete(max_cycles: 16) }
    expect(check.call).to include(single_entry_claimed: false, secondary_core_parked: false)
    events << { cycle: 5, op: :read, addr: lock, sel: 0xff, read_data: 0 }
    expect(check.call[:secondary_core_parked]).to be(false)
    events << { cycle: 6, op: :write, addr: lock, sel: 0x80, write_data: 0xff00_0000_0000_0000 }
    expect(check.call).to include(single_entry_claimed: true, secondary_core_parked: false)
    events << { cycle: 7, op: :write, addr: 0x1020, sel: 0xff, write_data: 0x1100_8000_0001 }
    events << { cycle: 8, op: :read, addr: lock, sel: 0xff, read_data: 0xff00_0000_0000_0000 }
    events << { cycle: 9, op: :write, addr: lock, sel: 0x80, write_data: 0xff00_0000_0000_0000 }
    expect(check.call[:secondary_core_parked]).to be(false)
    events << { cycle: 10, op: :write, addr: 0x1028, sel: 0xff, write_data: 0x1100_8000_0001 }
    expect(check.call[:secondary_core_parked]).to be(false)
    events.last[:write_data] = 0x1100_8000_0400
    expect(check.call[:secondary_core_parked]).to be(false)
    events.last[:write_data] = 0x1100_8000_0401
    events.last[:sel] = 0x80
    expect(check.call[:secondary_core_parked]).to be(false)
    events.last[:sel] = 0xff
    expect(check.call).to include(single_entry_claimed: true, secondary_core_parked: true)
    events << { cycle: 11, op: :read, addr: lock, sel: 0xff, read_data: 0 }
    events << { cycle: 12, op: :write, addr: lock, sel: 0x80, write_data: 0xff00_0000_0000_0000 }
    expect(check.call).to include(single_entry_claimed: false, secondary_core_parked: false)
  end

  it 'does not infer a parked core just from a completed mailbox and a fault-free trace' do
    trace_reader = lambda do |_sim|
      [
        {
          cycle: 12,
          op: :read,
          addr: tagged_program_addr,
          sel: 0xFF,
          write_data: nil,
          read_data: 0xAA
        }
      ]
    end
    fault_reader = ->(_sim) { [] }
    runner = described_class.new(
      component_class: double('component'),
      sim_factory: -> { sim },
      trace_reader: trace_reader,
      fault_reader: fault_reader
    )

    sim.runner_write_memory(
      RHDL::Examples::SPARC64::Integration::MAILBOX_STATUS,
      encode_u64_be(1),
      mapped: false
    )
    sim.runner_write_memory(
      RHDL::Examples::SPARC64::Integration::MAILBOX_VALUE,
      encode_u64_be(0xFFF0),
      mapped: false
    )

    result = runner.run_until_complete(max_cycles: 500, batch_cycles: 100)

    expect(result[:completed]).to be(true)
    expect(result[:timeout]).to be(false)
    expect(result[:boot_handoff_seen]).to be(true)
    expect(result[:secondary_core_parked]).to be(false)
    expect(result[:mailbox_status]).to eq(1)
    expect(result[:mailbox_value]).to eq(0xFFF0)
    expect(result[:wishbone_trace]).to eq(
      [
        RHDL::Examples::SPARC64::Integration::WishboneEvent.new(
          cycle: 12,
          op: :read,
          addr: RHDL::Examples::SPARC64::Integration::PROGRAM_BASE,
          sel: 0xFF,
          write_data: nil,
          read_data: 0xAA
        )
      ]
    )
  end

  it 'only refreshes the wishbone trace once when polling for completion' do
    trace_calls = 0
    fault_calls = 0
    trace_reader = lambda do |_sim|
      trace_calls += 1
      []
    end
    fault_reader = lambda do |_sim|
      fault_calls += 1
      []
    end
    runner = described_class.new(
      component_class: double('component'),
      sim_factory: -> { sim },
      trace_reader: trace_reader,
      fault_reader: fault_reader
    )

    allow(sim).to receive(:runner_run_cycles).and_wrap_original do |original, n|
      result = original.call(n)
      next result unless sim.instance_variable_get(:@clock) >= 300

      sim.runner_write_memory(
        RHDL::Examples::SPARC64::Integration::MAILBOX_STATUS,
        encode_u64_be(1),
        mapped: false
      )
      sim.runner_write_memory(
        RHDL::Examples::SPARC64::Integration::MAILBOX_VALUE,
        encode_u64_be(0x1234),
        mapped: false
      )
      result
    end

    result = runner.run_until_complete(max_cycles: 500, batch_cycles: 100)

    expect(result[:completed]).to be(true)
    expect(trace_calls).to eq(1)
    expect(fault_calls).to eq(3)
  end

  it 'requires native :sparc64 runner support by default' do
    non_sparc_sim = sim
    allow(non_sparc_sim).to receive(:runner_kind).and_return(:riscv)

    expect do
      described_class.new(
        component_class: double('component'),
        sim_factory: -> { non_sparc_sim }
      )
    end.to raise_error(RuntimeError, /requires native :sparc64 runner support/)
  end

  it 'captures a structured debug snapshot from the underlying simulator' do
    sim.set_signal('os2wb_inst__state', 7)
    sim.set_signal('os2wb_inst__wb_cycle', 1)
    sim.set_signal('os2wb_inst__wb_addr', 0x1000)
    sim.set_signal('sparc_0__ifu__errdp__fdp_erb_pc_f', 0x2000)
    sim.set_signal('sparc_0__tlu__misctl__ifu_npc_w', 0x2004)
    sim.set_signal('sparc_0__ifu__swl__thrfsm0__thr_state', 3)
    sim.set_signal('sparc_1__ifu__swl__thrfsm0__thr_state', 4)
    sim.set_signal('sparc_0__ifu__ifqctl__lsu_ifu_pcxpkt_ack_d', 1)
    sim.set_signal('sparc_0__ifu__ifqctl__ifu_lsu_pcxreq_d', 0)
    sim.set_signal('sparc_0__exu__irf__bw_r_irf_core__old_agp_d1', 2)
    sim.set_signal('sparc_0__exu__irf__bw_r_irf_core__new_agp_d2', 5)
    sim.set_signal('sparc_0__exu__irf__bw_r_irf_core__register02__wrens', 0xA)
    sim.set_signal('sparc_0__exu__irf__bw_r_irf_core__register02__rd_thread', 1)
    sim.set_signal('sparc_0__exu__irf__bw_r_irf_core__register02__save', 1)
    sim.set_signal('sparc_0__exu__irf__bw_r_irf_core__register02__wr_data', 0x1234)

    runner = described_class.new(
      component_class: double('component'),
      sim_factory: -> { sim }
    )
    sim.runner_write_memory(
      RHDL::Examples::SPARC64::Integration::MAILBOX_STATUS,
      encode_u64_be(1),
      mapped: false
    )
    sim.runner_write_memory(
      RHDL::Examples::SPARC64::Integration::MAILBOX_VALUE,
      encode_u64_be(0x55AA),
      mapped: false
    )

    runner.run_cycles(12)

    expect(runner.debug_snapshot).to include(
      reset: {
        cycle_counter: 12,
        mailbox_status: 1,
        mailbox_value: 0x55AA
      },
      bridge: include(
        state: 7,
        wb_cycle: true,
        wb_addr: 0x1000
      ),
      thread0: include(
        fetch_pc_f: 0x2000,
        npc_w: 0x2004,
        thread_states: [3]
      ),
      thread1: include(
        thread_states: [4]
      ),
      ifq: include(
        lsu_ifu_pcxpkt_ack_d: true,
        ifu_lsu_pcxreq_d: false
      ),
      irf: include(
        old_agp: 2,
        new_agp: 5,
        register02: include(
          wrens: 0xA,
          rd_thread: 1,
          save: true,
          wr_data: 0x1234
        )
      )
    )
  end

  it 'loads the component class through the importer-managed fast-boot path when requested' do
    component_class = double('component')
    expect(RHDL::Examples::SPARC64::Integration::ImportLoader).to receive(:load_component_class).with(
      top: 'S1Top',
      import_dir: nil,
      fast_boot: true
    ).and_return(component_class)

    runner = described_class.new(
      sim_factory: -> { sim },
      fast_boot: true
    )

    expect(runner.native?).to be(true)
  end

  it 'does not pre-reject compiler-backed input that contains overwide non-zero literals in the default rustc mode' do
    ir = RHDL::Codegen::CIRCT::IR
    wide_component_class = wide_component do
      ir::ModuleOp.new(
        name: 'wide_top',
        ports: [
          ir::Port.new(name: 'clk', direction: :in, width: 1),
          ir::Port.new(name: 'out', direction: :out, width: 1)
        ],
        nets: [ir::Net.new(name: 'store_buffer', width: 1_440)],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: 'out',
            expr: ir::Literal.new(
              value: -12_544_169_174_173_475_517_113_841_528_364_703_347_048_447,
              width: 145
            )
          )
        ],
        processes: []
      )
    end

    simulator = instance_double(
      RHDL::Sim::Native::IR::Simulator,
      native?: true,
      simulator_type: :ir_compile,
      runner_kind: :sparc64
    )
    expect(RHDL::Sim::Native::IR).not_to receive(:sim_json)
    expect(RHDL::Sim::Native::IR::Simulator).to receive(:new)
      .with(instance_of(RHDL::Sim::Native::IR::Plan), backend: :compile)
      .and_return(simulator)

    runner = described_class.new(component_class: wide_component_class, backend: :compile, strict_runner_kind: false)

    expect(runner.sim).to eq(simulator)
  end

  it 'does not pre-reject raw overwide literals that normalize into runtime-safe slices before compiler export' do
    skip 'IR compiler unavailable' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    ir = RHDL::Codegen::CIRCT::IR
    wide_literal = -12_544_169_174_173_475_517_113_841_528_364_703_347_048_447
    wide_component_class = wide_component do
      bus = ir::Signal.new(name: 'bus', width: 145)
      ir::ModuleOp.new(
        name: 'runtime_safe_wide_top',
        ports: [
          ir::Port.new(name: 'clk', direction: :in, width: 1),
          ir::Port.new(name: 'choose', direction: :in, width: 1),
          ir::Port.new(name: 'out', direction: :out, width: 1)
        ],
        nets: [ir::Net.new(name: 'bus', width: 145)],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: 'bus',
            expr: ir::Mux.new(
              condition: ir::Signal.new(name: 'choose', width: 1),
              when_true: ir::Literal.new(value: wide_literal, width: 145),
              when_false: ir::Literal.new(value: 0, width: 145),
              width: 145
            )
          ),
          ir::Assign.new(
            target: 'out',
            expr: ir::Slice.new(base: bus, range: 0..0, width: 1)
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )
    end

    runner = described_class.new(component_class: wide_component_class, backend: :compile, strict_runner_kind: false)
    [0, 1, 0].each do |choice|
      runner.sim.poke('choose', choice)
      runner.sim.evaluate
      expect(runner.sim.peek('out')).to eq(choice)
    end
  end

  it 'does not pre-reject overwide internal state when no non-zero literal exceeds 128 bits' do
    ir = RHDL::Codegen::CIRCT::IR
    wide_component_class = wide_component do
      ir::ModuleOp.new(
        name: 'wide_top',
        ports: [
          ir::Port.new(name: 'clk', direction: :in, width: 1),
          ir::Port.new(name: 'out', direction: :out, width: 1)
        ],
        nets: [ir::Net.new(name: 'store_buffer', width: 1_440)],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: 'out',
            expr: ir::Literal.new(value: 1, width: 1)
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )
    end

    simulator = instance_double(
      RHDL::Sim::Native::IR::Simulator,
      native?: true,
      simulator_type: :ir_compile,
      runner_kind: :sparc64
    )
    expect(RHDL::Sim::Native::IR).not_to receive(:sim_json)
    expect(RHDL::Sim::Native::IR::Simulator).to receive(:new)
      .with(instance_of(RHDL::Sim::Native::IR::Plan), backend: :compile)
      .and_return(simulator)

    runner = described_class.new(component_class: wide_component_class, backend: :compile, strict_runner_kind: false)

    expect(runner.sim).to eq(simulator)
  end

  it 'allows full rustc compiler mode to flow through for overwide plain-core runtime state' do
    ir = RHDL::Codegen::CIRCT::IR
    wide_component_class = wide_component do
      packet_reg = ir::Signal.new(name: 'packet_reg', width: 145)
      ir::ModuleOp.new(
        name: 'wide_top',
        ports: [
          ir::Port.new(name: 'clk', direction: :in, width: 1),
          ir::Port.new(name: 'load', direction: :in, width: 1),
          ir::Port.new(name: 'flag', direction: :in, width: 1),
          ir::Port.new(name: 'opcode', direction: :in, width: 4),
          ir::Port.new(name: 'tag', direction: :in, width: 12),
          ir::Port.new(name: 'payload_hi', direction: :in, width: 64),
          ir::Port.new(name: 'payload_lo', direction: :in, width: 64),
          ir::Port.new(name: 'out', direction: :out, width: 1)
        ],
        nets: [],
        regs: [ir::Reg.new(name: 'packet_reg', width: 145, reset_value: 0)],
        assigns: [
          ir::Assign.new(
            target: 'out',
            expr: ir::Slice.new(base: packet_reg, range: 144..144, width: 1)
          )
        ],
        processes: [
          ir::Process.new(
            name: 'capture_packet',
            clocked: true,
            clock: 'clk',
            statements: [
              ir::SeqAssign.new(
                target: :packet_reg,
                expr: ir::Mux.new(
                  condition: ir::Signal.new(name: 'load', width: 1),
                  when_true: ir::Concat.new(
                    parts: [
                      ir::Signal.new(name: 'flag', width: 1),
                      ir::Signal.new(name: 'opcode', width: 4),
                      ir::Signal.new(name: 'tag', width: 12),
                      ir::Signal.new(name: 'payload_hi', width: 64),
                      ir::Signal.new(name: 'payload_lo', width: 64)
                    ],
                    width: 145
                  ),
                  when_false: packet_reg,
                  width: 145
                )
              )
            ]
          )
        ],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )
    end

    simulator = instance_double(
      RHDL::Sim::Native::IR::Simulator,
      native?: true,
      simulator_type: :ir_compile,
      runner_kind: :sparc64
    )
    previous = ENV['RHDL_IR_COMPILER_FORCE_RUSTC']

    expect(RHDL::Sim::Native::IR).not_to receive(:sim_json)
    expect(RHDL::Sim::Native::IR::Simulator).to receive(:new) do |plan, backend:|
      expect(plan).to be_a(RHDL::Sim::Native::IR::Plan)
      expect(backend).to eq(:compile)
      expect(ENV['RHDL_IR_COMPILER_FORCE_RUSTC']).to eq(previous)
      simulator
    end

    runner = described_class.new(
      component_class: wide_component_class,
      backend: :compile,
      strict_runner_kind: false,
      compiler_mode: :rustc
    )

    expect(runner.sim).to eq(simulator)
    expect(ENV['RHDL_IR_COMPILER_FORCE_RUSTC']).to eq(previous)
  end

  it 'rejects removed auto/runtime-only compiler modes for SPARC64' do
    component_class = Class.new do
      define_singleton_method(:to_flat_circt_nodes) do
        RHDL::Codegen::CIRCT::IR::ModuleOp.new(
          name: 'tiny_top',
          ports: [
            RHDL::Codegen::CIRCT::IR::Port.new(name: 'clk', direction: :in, width: 1),
            RHDL::Codegen::CIRCT::IR::Port.new(name: 'out', direction: :out, width: 1)
          ],
          nets: [],
          regs: [],
          assigns: [],
          processes: [],
          instances: [],
          memories: [],
          write_ports: [],
          sync_read_ports: [],
          parameters: {}
        )
      end
    end

    expect do
      described_class.new(
        component_class: component_class,
        backend: :compile,
        strict_runner_kind: false,
        compiler_mode: :auto
      )
    end.to raise_error(ArgumentError, /rustc-only/)

    expect do
      described_class.new(
        component_class: component_class,
        backend: :compile,
        strict_runner_kind: false,
        compiler_mode: :runtime_only
      )
    end.to raise_error(ArgumentError, /rustc-only/)
  end

  it 'builds and executes a real compiled simulator by default' do
    skip 'IR compiler unavailable' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(component_class: RHDL::HDL::BitwiseNot, strict_runner_kind: false)
    expect(runner.compiler_mode).to eq(:rustc)
    expect(runner.sim.backend).to eq(:compile)
    expect(runner.sim.compiled?).to be(true)
    runner.sim.poke('a', 0)
    runner.sim.evaluate
    expect(runner.sim.peek('y')).to eq(255)
  ensure
    runner&.sim&.close
  end

  it 'preserves the compiler environment after a failed compile and rejects the removed mode on every attempt' do
    skip 'IR compiler unavailable' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    key = 'RHDL_IR_COMPILER_FORCE_RUNTIME_ONLY'
    previous = ENV[key]
    ENV[key] = '1'
    2.times do
      expect do
        described_class.new(component_class: RHDL::HDL::BitwiseNot, strict_runner_kind: false)
      end.to raise_error(RuntimeError, /FORCE_RUNTIME_ONLY has been removed/)
      expect(ENV[key]).to eq('1')
    end
  ensure
    ENV[key] = previous if key
  end

  it 'leaves the compiler environment untouched when initializing a different backend' do
    key = 'RHDL_IR_COMPILER_FORCE_RUSTC'
    previous = ENV[key]
    ENV[key] = '0'
    expect(RHDL::Sim::Native::IR::Simulator).to receive(:new).with(anything, backend: :jit).and_return(sim)
    described_class.new(component_class: RHDL::HDL::BitwiseNot, backend: :jit)
    expect(ENV[key]).to eq('0')
  ensure
    ENV[key] = previous
  end

  describe 'compiled models' do
    around do |example|
      Dir.mktmpdir('sparc64-models-') do |dir|
        @import_dir = File.join(dir, 'import')
        @cache = File.join(dir, 'models')
        FileUtils.mkdir_p(@import_dir)
        @report = File.join(@import_dir, 'import_report.json')
        File.write(@report, '{"artifacts":{"runtime_json_path":"old.runtime.json"}}')
        File.write(File.join(@import_dir, 'old.runtime.json'), 'obsolete')
        example.run
      end
    end

    def build(component = RHDL::HDL::BitwiseNot)
      described_class.new(component_class: component, backend: :interpreter,
                          import_dir: @import_dir, model_cache: @cache, strict_runner_kind: false)
    end

    it 'ignores stale and unsigned runtime JSON reports and leaves imported sources alone' do
      expect(RHDL::Sim::Native::IR).not_to receive(:sim_json)
      before = File.read(@report)
      runner = build
      runner.sim.poke('a', 42)
      runner.sim.evaluate
      expect(runner.sim.peek('y')).to eq(213)
      expect(File.read(@report)).to eq(before)
      expect(File.read(File.join(@import_dir, 'old.runtime.json'))).to eq('obsolete')
    ensure
      runner&.sim&.close
    end

    it 'compiles once on a cold cache and isolates the state of simultaneous runners' do
      expect(RHDL::Sim::Native::IR::Plan).to receive(:compile).once.and_call_original
      first = build
      second = build
      [first, second].each_with_index { |runner, i| runner.sim.poke('a', i) }
      [first, second].each { |runner| runner.sim.evaluate }
      expect([first.sim.peek('y'), second.sim.peek('y')]).to eq([255, 254])
      expect(Dir.glob(File.join(@cache, '*', 'manifest.json')).size).to eq(1)
    ensure
      first&.sim&.close
      second&.sim&.close
    end

    it 'selects a different model after edits in the same import directory' do
      [0, 1].each do |value|
        component = wide_component do
          ir = RHDL::Codegen::CIRCT::IR
          ir::ModuleOp.new(name: 'edit', ports: [ir::Port.new(name: 'y', direction: :out, width: 1)],
                           assigns: [ir::Assign.new(target: 'y', expr: ir::Literal.new(value: value, width: 1))],
                           nets: [], regs: [], processes: [])
        end
        runner = build(component)
        runner.sim.evaluate
        expect(runner.sim.peek('y')).to eq(value)
      ensure
        runner&.sim&.close
      end
      expect(Dir.glob(File.join(@cache, '*', 'manifest.json')).size).to eq(2)
    end

    it 'publishes no partial model or report change when compilation fails' do
      before = File.read(@report)
      allow(RHDL::Sim::Native::IR::Plan).to receive(:compile).and_raise('interrupted')
      expect { build }.to raise_error('interrupted')
      expect(File.read(@report)).to eq(before)
      expect(Dir.children(@cache).reject { |name| name.end_with?('.lock') }).to be_empty
    end
  end
end
