# frozen_string_literal: true

require 'spec_helper'
require_relative '../component_clock'
require_relative '../../../../../examples/gameboy/hdl/gameboy'

RSpec.describe RHDL::Examples::GameBoy::SM83 do
  # Reuse only the compiled text. Each scenario receives fresh registers and RAM.
  before(:context) { @mlir = described_class.to_mlir_hierarchy(fresh: true) }

  def with_cpu(ruby: true, backend: :interpreter)
    GameboyComponentClock.run(described_class, program: @mlir, clock: :clk, reset: :reset_n, ruby: ruby, backend: backend,
                             clken: 1, wait_n: 1, int_n: 1, nmi_n: 1, busrq_n: 1) do |driver|
      @cpu = driver
      yield
    end
  end

  def load_program(*bytes)
    @vector = 0x50
    @memory = Hash.new(0)
    bytes.each_with_index { |byte, addr| @memory[addr] = byte }
    @cpu.tick(reset_n: 0, int_n: 1)
    @cpu.drive(reset_n: 1)
  end

  # Sample the externally visible transfer once in T2 and drive the
  # selected byte through the entire T-state, just like a cartridge.
  def instruction
    transfers = []
    6.times do |m|
      4.times do |t|
        expect(@cpu[:debug_m_cycle]).to eq(m + 1)
        expect(@cpu[:debug_t_state]).to eq(t + 1)
        addr = @cpu[:addr_bus]
        if t == 1
          if @cpu[:iorq_n] == 0
            expect(@cpu[:mreq_n]).to eq(1)
            transfers << :ack
          elsif @cpu[:wr_n] == 0
            expect(@cpu[:mreq_n]).to eq(0)
            @memory[addr] = @cpu[:data_out]
            transfers << [:write, addr, @memory[addr]]
          elsif @cpu[:rd_n] == 0
            expect(@cpu[:mreq_n]).to eq(0)
            transfers << [:read, addr]
          else
            expect(@cpu[:mreq_n]).to eq(1)
            transfers << :idle
          end
        end
        # A floating data bus reads high. During interrupt entry this
        # must never decode as a spurious RST $38.
        byte = @cpu[:rd_n] == 0 ? @memory[addr] : 0xff
        @cpu.tick(data_in: @cpu[:iorq_n] == 0 ? @vector : byte)
      end
      return transfers if @cpu[:debug_m_cycle] == 1
    end
    raise 'Instruction did not complete in six machine cycles'
  end

  # Each digit gives the number of four-clock machine cycles for one
  # opcode with Z and C initially clear. STOP follows T80's second
  # padding-byte fetch. Test illegal instructions separately.
  let(:machine_cycles) do
    %w[
      1322112152221121
      2322112132221121
      3322112122221121
      3322333122221121
      1111112111111121
      1111112111111121
      1111112111111121
      2222221211111121
      1111112111111121
      1111112111111121
      1111112111111121
      1111112111111121
      5344642424323624
      534-6424243-3-24
      332--424414---24
      3321-4243241--24
    ].join.freeze
  end

  it 'takes the expected machine cycles for every documented opcode and CB addressing mode', timeout: 120 do
    with_cpu(ruby: false) do
      errors = {}
      machine_cycles.each_char.with_index do |count, opcode|
        next if count == '-'

        load_program(opcode, 0, 0)
        actual = instruction.length
        errors[format('%02X', opcode)] = [actual, count.to_i] unless actual == count.to_i
      end
      256.times do |ext|
        load_program(0xcb, ext)
        expected = (ext & 7) == 6 ? (ext.between?(0x40, 0x7f) ? 3 : 4) : 2
        actual = instruction.length
        errors[format('CB %02X', ext)] = [actual, expected] unless actual == expected
      end
      expect(errors).to eq({})
    end
  end

  it 'adjusts every accumulator and ZNHC combination with DAA after POP AF', timeout: 120 do
    with_cpu(ruby: false, backend: :compile) do
      # One byte per machine cycle. Use the whole 8 KiB stack at $C000
      # to supply AF values, including ones ordinary BCD arithmetic cannot produce.
      [0x31, 0x00, 0xc0].each { |byte| @cpu.tick(4, data_in: byte) }
      16.times do |flags|
        256.times do |a|
          [0xf1, flags << 4, a, 0x27].each { |byte| @cpu.tick(4, data_in: byte) }
          n, h, c = flags[2], flags[1], flags[0]
          expected = a
          if n == 1
            expected -= 0x60 if c == 1
            expected -= 0x06 if h == 1
          else
            c = 1 if a > 0x99
            expected += 0x60 if c == 1
            expected += 0x06 if h == 1 || (a & 15) > 9
          end
          expected &= 0xff
          f = (expected.zero? ? 0x80 : 0) | (n << 6) | (c << 4)
          expect([@cpu[:debug_acc], @cpu[:debug_f]]).to eq([expected, f]),
            format('DAA with A=$%02X, F=$%02X', a, flags << 4)
        end
      end
      expect([@cpu[:debug_pc], @cpu[:debug_sp]]).to eq([0x2003, 0xe000])
    end
  end

  it 'runs all 64 CB rotate and shift opcodes with carry, zero flags and (HL) writeback', timeout: 120 do
    with_cpu(ruby: false) do
      sources = %i[debug_b debug_c debug_d debug_e debug_h debug_l memory debug_acc]
      # Input, incoming carry, result, outgoing carry for each CB group.
      cases = [[0x81, 0, 0x03, 1], [0x81, 0, 0xc0, 1], [0x40, 1, 0x81, 0], [0x40, 1, 0xa0, 0],
               [0x81, 0, 0x02, 1], [0x81, 0, 0xc0, 1], [0x81, 1, 0x18, 0], [0x81, 0, 0x40, 1]]
      cases.each_with_index do |vector, group|
        sources.each_with_index do |source, index|
          [vector, [0, 0, 0, 0]].each do |value, carry, result, next_carry|
            setup = index == 6 ? [0x21, 0x23, 0xc1] : []
            load_program(*setup, 6 + (index << 3), value, carry == 1 ? 0x37 : 0, 0xcb, (group << 3) | index)
            instruction if index == 6
            2.times { instruction }
            transfers = instruction
            actual = index == 6 ? @memory[0xc123] : @cpu[source]
            expect(actual).to eq(result)
            expect(@cpu[:debug_f]).to eq((next_carry << 4) | (result.zero? ? 0x80 : 0))
            expect(transfers.last(2)).to eq([[:read, 0xc123], [:write, 0xc123, result]]) if index == 6
          end
        end
      end
    end
  end

  it 'holds every illegal opcode in lockup even with an interrupt and recovers at reset', timeout: 60 do
    with_cpu(ruby: false) do
      [0xd3, 0xdb, 0xdd, 0xe3, 0xe4, 0xeb, 0xec, 0xed, 0xf4, 0xfc, 0xfd].each do |opcode|
        load_program(opcode, 0x3c)
        expect(instruction).to eq([[:read, 0]])
        @cpu.tick(12, int_n: 0, data_in: 0x3c)
        expect(@cpu[:debug_pc]).to eq(1)
        expect(@cpu[:debug_acc]).to eq(0)
        expect(@cpu[:mreq_n]).to eq(1)
      end
      load_program(0x3c)
      instruction
      expect(@cpu[:debug_acc]).to eq(1)
    end
  end

  it 'preserves observable CPU state while paused and resumes the interrupted instruction', timeout: 60 do
    with_cpu do
      load_program(0x31, 0x10, 0xc0, 0x01, 0x34, 0x12, 0x11, 0x78, 0x56, 0x21, 0xbc, 0x9a, 0x3e, 0x7a, 0x37, 0x3c)
      6.times { instruction }
      pins = %i[debug_sp debug_b debug_c debug_d debug_e debug_h debug_l debug_acc debug_f debug_pc
                debug_ir debug_m_cycle debug_t_state]
      @cpu.tick(2, data_in: 0x3c)
      saved = [0xc010, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0x7a, 0x10, 15, 0x3c, 1, 3]
      expect(pins.map { |pin| @cpu[pin] }).to eq(saved)
      @cpu.tick(7, clken: 0, data_in: 0xff)
      expect(pins.map { |pin| @cpu[pin] }).to eq(saved)
      @cpu.tick(2, clken: 1)
      expect(@cpu[:debug_acc]).to eq(0x7b)
      expect(@cpu[:debug_pc]).to eq(16)
    end
  end

  def expect_interrupt(return_pc)
    expect(instruction).to eq([:idle, [:write, 0xc0ff, return_pc >> 8], [:write, 0xc0fe, return_pc & 255],
                               :ack, :ack])
    expect(@cpu[:debug_pc]).to eq(@vector)
    expect(@cpu[:debug_sp]).to eq(0xc0fe)
  end

  it 'takes a pending interrupt after the instruction following EI and returns to the saved PC', timeout: 60 do
    with_cpu do
      load_program(0x31, 0, 0xc1, 0xfb, 0x3e, 0x47, 0x3c) # LD SP, EI, LD A,$47, INC A
      @memory[@vector] = 0xd9 # RETI
      instruction
      @cpu.drive(int_n: 0)
      expect(instruction).to eq([[:read, 3]])
      expect(instruction).to eq([[:read, 4], [:read, 5]])
      expect_interrupt(6)
      @cpu.drive(int_n: 1)
      expect(@cpu[:debug_acc]).to eq(0x47)
      expect(instruction.length).to eq(4)
      expect(@cpu[:debug_pc]).to eq(6)
      expect(@cpu[:debug_sp]).to eq(0xc100)
      instruction
      expect(@cpu[:debug_acc]).to eq(0x48)
    end
  end

  it 'disables interrupts immediately on DI and cancels an outstanding EI', timeout: 60 do
    with_cpu(ruby: false) do
      load_program(0xfb, 0xf3, 0x3c, 0x3c)
      instruction
      @cpu.drive(int_n: 0)
      3.times { instruction }
      expect(@cpu[:debug_pc]).to eq(4)
      expect(@cpu[:debug_acc]).to eq(2)

      # After EI and NOP, DI wins if IF arrives after its fetch starts.
      load_program(0xfb, 0x00, 0xf3, 0x3c)
      2.times { instruction }
      @cpu.tick(int_n: 1)
      @cpu.tick(3, int_n: 0, data_in: 0xf3)
      expect(instruction).to eq([[:read, 3]])
      expect(@cpu[:debug_acc]).to eq(1)
    end
  end

  it 'discards the opcode if an enabled interrupt arrives on the first fetch clock', timeout: 60 do
    with_cpu do
      # The pending request is visible before DI can execute. After RETI
      # the CPU must retry DI, then reach INC A.
      load_program(0x31, 0, 0xc1, 0xfb, 0x00, 0xf3, 0x3c)
      @memory[@vector] = 0xd9
      3.times { instruction }
      @cpu.drive(int_n: 0)
      expect(instruction).to eq([[:read, 5], [:write, 0xc0ff, 0], [:write, 0xc0fe, 5], :ack, :ack])
      expect(@cpu[:debug_pc]).to eq(@vector)
      @cpu.drive(int_n: 1)
      instruction
      expect(@cpu[:debug_pc]).to eq(5)
      expect(instruction).to eq([[:read, 5]])
      expect(instruction).to eq([[:read, 6]])
      expect(@cpu[:debug_acc]).to eq(1)
    end
  end

  it 'finishes the CB opcode before a five-cycle interrupt when IF arrives between bytes', timeout: 60 do
    with_cpu do
      # SWAP A and RLC A with A=$91. EI and NOP have already enabled IME.
      [[0x37, 0x19, 0x00], [0x07, 0x23, 0x10]].each do |opcode, result, flags|
        load_program(0x31, 0, 0xc1, 0x3e, 0x91, 0xfb, 0x00, 0xcb, opcode, 0x3c)
        @vector = 0x48
        @memory[@vector] = 0xd9 # RETI
        4.times { instruction }
        @cpu.tick(4, data_in: 0xcb)
        @cpu.tick(int_n: 0, data_in: opcode)
        expect([@cpu[:debug_m_cycle], @cpu[:rd_n], @cpu[:addr_bus]]).to eq([2, 0, 8])
        @cpu.tick(3, data_in: opcode)
        expect_interrupt(9)
        expect([@cpu[:debug_acc], @cpu[:debug_f]]).to eq([result, flags])
        @cpu.drive(int_n: 1)
        expect(instruction.length).to eq(4)
        expect([@cpu[:debug_pc], @cpu[:debug_sp]]).to eq([9, 0xc100])
        expect(instruction).to eq([[:read, 9]])
        expect(@cpu[:debug_acc]).to eq(result + 1)
      end
    end
  end

  it 'services a request during HALT before executing the following opcode', timeout: 60 do
    with_cpu do
      load_program(0x31, 0, 0xc1, 0xfb, 0x00, 0x76, 0x3c)
      4.times { instruction }
      expect(@cpu[:halt_n]).to eq(0)
      expect(@cpu[:debug_pc]).to eq(6)
      expect(instruction).to eq([:idle])
      @cpu.drive(int_n: 0)
      expect_interrupt(6)
      expect(@cpu[:halt_n]).to eq(1)
      expect(@cpu[:debug_acc]).to eq(0)
    end
  end

  it 'repeats only the next fetch address when HALT executes with IME clear and a pending request', timeout: 60 do
    with_cpu do
      load_program(0x76, 0x3e, 0x3c)
      @cpu.drive(int_n: 0)
      instruction
      expect(@cpu[:halt_n]).to eq(1)
      expect(instruction).to eq([[:read, 1], [:read, 1]])
      expect(@cpu[:debug_acc]).to eq(0x3e)
      expect(@cpu[:debug_pc]).to eq(2)
      instruction
      expect(@cpu[:debug_acc]).to eq(0x3f)
      expect(@cpu[:debug_pc]).to eq(3)
    end
  end

  it 'wakes without vectoring on a request that arrives after HALT with IME clear', timeout: 60 do
    with_cpu(ruby: false) do
      load_program(0x76, 0x3c)
      instruction
      expect(@cpu[:halt_n]).to eq(0)
      expect(instruction).to eq([:idle])
      @cpu.drive(int_n: 0)
      expect(instruction).to eq([[:read, 1]])
      expect(@cpu[:debug_acc]).to eq(1)
      expect(@cpu[:debug_pc]).to eq(2)
    end
  end

  it 'preserves the HALT bug if IF arrives exactly as HALT retires', timeout: 60 do
    with_cpu do
      load_program(0x76, 0x3e, 0x3c)
      instruction
      @cpu.drive(int_n: 0)
      expect(instruction).to eq([[:read, 1], [:read, 1]])
      expect(@cpu[:debug_acc]).to eq(0x3e)
      expect(@cpu[:debug_pc]).to eq(2)
    end
  end

  it 'samples the final data byte on T3 of a memory read', timeout: 60 do
    with_cpu do
      load_program(0x21, 0x44, 0xff, 0x7e)
      instruction
      @cpu.tick(4, data_in: 0x7e)
      @cpu.tick(2, data_in: 152)
      expect(@cpu[:debug_t_state]).to eq(3)
      expect(@cpu[:addr_bus]).to eq(0xff44)
      expect(@cpu[:rd_n]).to eq(0)
      @cpu.tick(data_in: 153)
      @cpu.tick(data_in: 0xff)
      expect(@cpu[:debug_acc]).to eq(153)
    end
  end

  def prepare_stack(opcode, condition, taken)
    # Set Z using XOR A or clear it using INC A, and set C with SCF.
    flag = (condition.odd? == taken)
    z = condition < 2 && flag
    c = condition >= 2 && flag
    load_program(0x31, 0x00, 0xc1, z ? 0xaf : 0x3c, c ? 0x37 : 0, opcode, 0x34, 0x12)
    3.times { instruction }
    expect(@cpu[:debug_sp]).to eq(0xc100)
    expect(@cpu[:debug_pc]).to eq(5)
    expect(@cpu[:debug_f] & 0x90).to eq((z ? 0x80 : 0) | (c ? 0x10 : 0))
  end

  it 'pushes the return address in M5 and M6 and pops it after the conditional RET wait', timeout: 60 do
    with_cpu do
      prepare_stack(0xc4, 0, true) # CALL NZ
      @memory[0x1234] = 0xc0       # RET NZ
      expect(instruction).to eq([[:read, 5], [:read, 6], [:read, 7], :idle,
                                 [:write, 0xc0ff, 0], [:write, 0xc0fe, 8]])
      expect(@cpu[:debug_pc]).to eq(0x1234)
      expect(@cpu[:debug_sp]).to eq(0xc0fe)
      expect(instruction).to eq([[:read, 0x1234], :idle, [:read, 0xc0fe], [:read, 0xc0ff], :idle])
      expect(@cpu[:debug_pc]).to eq(8)
      expect(@cpu[:debug_sp]).to eq(0xc100)
    end
  end

  it 'reads both address bytes for all four CALL conditions and skips the push when false', timeout: 60 do
    with_cpu(ruby: false) do
      [0xc4, 0xcc, 0xd4, 0xdc].each_with_index do |opcode, condition|
        [false, true].each do |taken|
          prepare_stack(opcode, condition, taken)
          transfers = [[:read, 5], [:read, 6], [:read, 7]]
          transfers += [:idle, [:write, 0xc0ff, 0], [:write, 0xc0fe, 8]] if taken
          expect(instruction).to eq(transfers)
          expect(@cpu[:debug_pc]).to eq(taken ? 0x1234 : 8)
          expect(@cpu[:debug_sp]).to eq(taken ? 0xc0fe : 0xc100)
        end
      end
    end
  end

  it 'does not touch the stack for untaken RET and uses five cycles for each taken condition', timeout: 60 do
    with_cpu(ruby: false) do
      [0xc0, 0xc8, 0xd0, 0xd8].each_with_index do |opcode, condition|
        [false, true].each do |taken|
          prepare_stack(opcode, condition, taken)
          @memory[0xc100] = 0x89
          @memory[0xc101] = 0x67
          transfers = [[:read, 5], :idle]
          transfers += [[:read, 0xc100], [:read, 0xc101], :idle] if taken
          expect(instruction).to eq(transfers)
          expect(@cpu[:debug_pc]).to eq(taken ? 0x6789 : 6)
          expect(@cpu[:debug_sp]).to eq(taken ? 0xc102 : 0xc100)
        end
      end
    end
  end

  it 'pushes both bytes after the RST idle cycle for every restart vector', timeout: 90 do
    with_cpu(ruby: false) do
      8.times do |index|
        vector = index * 8
        load_program(0x31, 0x00, 0xc1, 0xc7 | vector)
        instruction
        expect(instruction).to eq([[:read, 3], :idle, [:write, 0xc0ff, 0], [:write, 0xc0fe, 4]])
        expect(@cpu[:debug_pc]).to eq(vector)
        expect(@cpu[:debug_sp]).to eq(0xc0fe)
      end
    end
  end

  it 'computes ADD HL carries out of bits 11 and 15 and preserves only Z', timeout: 90 do
    with_cpu(ruby: false) do
      # Initial SUB A sets Z and N. SCF sets C so the no-carry case has to clear it.
      [[0x01, 0x0fff, 1, 0x1000, 0xa0], # BC, half carry
       [0x11, 0xf000, 0x1000, 0, 0x90], # DE, carry
       [0x21, 0xffff, 0xffff, 0xfffe, 0xb0], # HL, both
       [0x31, 0x2000, 3, 0x2003, 0x80]].each do |load, hl, operand, result, flags|
        load_program(0x97, 0x37, 0x21, hl & 255, hl >> 8, load, operand & 255, operand >> 8, load | 8)
        4.times { instruction }
        expect(instruction.length).to eq(2)
        expect((@cpu[:debug_h] << 8) | @cpu[:debug_l]).to eq(result)
        expect(@cpu[:debug_f]).to eq(flags)
      end
    end
  end

  it 'clears N and H on CCF even when the previous carry was set', timeout: 90 do
    with_cpu(ruby: false) do
      load_program(0xaf, 0x37, 0x3f, 0x3f) # XOR A, SCF, CCF, CCF
      3.times { instruction }
      expect(@cpu[:debug_f]).to eq(0x80)
      instruction
      expect(@cpu[:debug_f]).to eq(0x90)
    end
  end
end
