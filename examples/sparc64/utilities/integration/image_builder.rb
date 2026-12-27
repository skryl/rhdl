# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'open3'

require_relative 'constants'
require_relative 'toolchain'

module RHDL
  module Examples
    module SPARC64
      module Integration
        class ProgramImageBuilder
          BOOT_PROGRAM_ENTRY = PROGRAM_BASE
          PROGRAM_ENTRY_LOCK_ADDR = Integration::PROGRAM_ENTRY_LOCK_ADDR

          BuildResult = Struct.new(
            :program,
            :build_dir,
            :boot_source_path,
            :boot_object_path,
            :boot_elf_path,
            :boot_bin_path,
            :program_source_path,
            :program_object_path,
            :program_elf_path,
            :program_bin_path,
            keyword_init: true
          ) do
            def boot_bytes
              @boot_bytes ||= File.binread(boot_bin_path)
            end

            def program_bytes
              @program_bytes ||= File.binread(program_bin_path)
            end
          end

          attr_reader :cache_root

          def initialize(cache_root: File.expand_path('../../../../tmp/sparc64_program_images', __dir__))
            @cache_root = File.expand_path(cache_root)
          end

          def build(program)
            build_dir = File.join(cache_root, build_key(program))
            FileUtils.mkdir_p(build_dir)
            # Different simulator backends can request the same image pair.
            File.open(File.join(build_dir, '.build.lock'), 'a') do |lock|
              lock.flock(File::LOCK_EX)
              build_images(program, build_dir)
            end
          end

          private

          def build_images(program, build_dir)
            boot_source_path = File.join(build_dir, 'boot.s')
            boot_object_path = File.join(build_dir, 'boot.o')
            boot_elf_path = File.join(build_dir, 'boot.elf')
            boot_bin_path = File.join(build_dir, 'boot.bin')
            program_source_path = File.join(build_dir, "#{program.name}.s")
            program_object_path = File.join(build_dir, "#{program.name}.o")
            program_elf_path = File.join(build_dir, "#{program.name}.elf")
            program_bin_path = File.join(build_dir, "#{program.name}.bin")
            boot_linker_path = File.join(build_dir, 'boot.ld')
            program_linker_path = File.join(build_dir, 'program.ld')

            result = BuildResult.new(
              program: program,
              build_dir: build_dir,
              boot_source_path: boot_source_path,
              boot_object_path: boot_object_path,
              boot_elf_path: boot_elf_path,
              boot_bin_path: boot_bin_path,
              program_source_path: program_source_path,
              program_object_path: program_object_path,
              program_elf_path: program_elf_path,
              program_bin_path: program_bin_path
            )
            return result if File.size?(boot_bin_path) && File.size?(program_bin_path)

            assembler = Toolchain.llvm_mc

            File.write(boot_source_path, boot_source(program))
            File.write(boot_linker_path, boot_linker_script)
            compile_source(assembler, boot_source_path, boot_object_path)
            link_object(boot_object_path, boot_linker_path, boot_elf_path)
            objcopy_binary(boot_elf_path, boot_bin_path)

            File.write(program_source_path, program_source(program))
            File.write(program_linker_path, program_linker_script)
            compile_source(assembler, program_source_path, program_object_path)
            link_object(program_object_path, program_linker_path, program_elf_path)
            objcopy_binary(program_elf_path, program_bin_path)

            result
          end

          def build_key(program)
            # Include the generated prologue. The same guest body can be
            # built with or without the single-entry lock and parking loop.
            Digest::SHA256.hexdigest([
              program.name,
              boot_source(program),
              boot_linker_script,
              program_source(program),
              program_linker_script
            ].join("\n"))
          end

          def compile_source(assembler, source_path, object_path)
            run!(
              assembler,
              *Toolchain::MC_FLAGS,
              source_path,
              '-o',
              object_path
            )
          end

          def link_object(object_path, linker_path, elf_path)
            run!(
              Toolchain.ld_lld,
              '-m', 'elf64_sparc',
              '--image-base=0',
              '-T', linker_path,
              object_path,
              '-o',
              elf_path
            )
          end

          def objcopy_binary(elf_path, bin_path)
            pending = "#{bin_path}.pending"
            run!(
              Toolchain.llvm_objcopy,
              '-O', 'binary',
              elf_path,
              pending
            )
            File.rename(pending, bin_path)
          ensure
            FileUtils.rm_f(pending)
          end

          def run!(*cmd)
            stdout, stderr, status = Open3.capture3(*cmd)
            return if status.success?

            raise "command failed: #{cmd.join(' ')}\n#{stdout}\n#{stderr}"
          end

          def boot_source(_program)
            branch_words = 4.times.map do |index|
              format('0x%08X', boot_branch_word(index * 4))
            end

            <<~ASM
              .section .text
              .global _start
            _start:
              .word #{branch_words[0]}
              .word #{branch_words[1]}
              .word #{branch_words[2]}
              .word #{branch_words[3]}
              nop
              nop
              nop
              nop

              # Power-on reset reaches this slot in the high W1 PROM window.
              # The low branch table above runs at a different virtual PC.
              sethi %hi(program_entry), %g6
              jmpl %g6 + %lo(program_entry), %g0
              nop
              nop
              nop
              nop
              nop
              nop
            ASM
          end

          def boot_branch_word(slot_offset)
            pc = 0x8000 + slot_offset
            disp = (BOOT_PROGRAM_ENTRY - pc) >> 2
            raise "boot branch target out of range for slot #{slot_offset}" unless disp.between?(0, 0x3F_FFFF)

            0x3080_0000 | disp
          end

          def boot_linker_script
            <<~LD
              program_entry = #{format('0x%X', BOOT_PROGRAM_ENTRY)};
              SECTIONS {
                . = 0x8000;
                .text : { *(.text*) }
              }
            LD
          end

          def program_linker_script
            <<~LD
              SECTIONS {
                . = #{format('0x%X', PROGRAM_BASE)};
                .text : { *(.text*) }
                .rodata : { *(.rodata*) }
                .data : { *(.data*) }
                .bss : { *(.bss*) *(COMMON) }
              }
            LD
          end

          def single_entry_prologue
            <<~ASM
              # Let both cores reach DRAM handoff, then park the loser here.
              sethi %hi(PROGRAM_ENTRY_LOCK), %g6
              or %g6, %lo(PROGRAM_ENTRY_LOCK), %g6
              rd %asr26, %g5
              ldstub [%g6], %g7
              cmp %g7, 0
              be benchmark_entry
              nop
              # The one-time delay-slot store witnesses entry into the loop.
              ba benchmark_parking_loop
              stx %g5, [%g6 + PARKED_ASR26 - PROGRAM_ENTRY_LOCK]
            benchmark_parking_loop:
              ba benchmark_parking_loop
              nop
            benchmark_entry:
              stx %g5, [%g6 + ENTRY_OWNER_ASR26 - PROGRAM_ENTRY_LOCK]
            ASM
          end

          def program_source(program)
            <<~ASM
              .equ PROGRAM_BASE, #{format('0x%X', PROGRAM_BASE)}
              .equ STACK_TOP, #{format('0x%X', STACK_TOP)}
              .equ MAILBOX_STATUS, #{format('0x%X', MAILBOX_STATUS)}
              .equ MAILBOX_VALUE, #{format('0x%X', MAILBOX_VALUE)}
              .equ PROGRAM_ENTRY_LOCK, #{format('0x%X', PROGRAM_ENTRY_LOCK_ADDR)}
              .equ ENTRY_OWNER_ASR26, #{format('0x%X', ENTRY_OWNER_ASR26)}
              .equ PARKED_ASR26, #{format('0x%X', PARKED_ASR26)}
              .equ DUAL_CORE_SLOTS, #{format('0x%X', DUAL_CORE_SLOTS)}

              .section .text
                nop
                nop
                nop
                nop
                nop
                nop
                nop
                nop

              #{single_entry_prologue unless program.respond_to?(:cores) && program.cores == 2}
              #{program.program_source}
            ASM
          end
        end
      end
    end
  end
end
