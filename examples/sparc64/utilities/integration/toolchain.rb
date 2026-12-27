# frozen_string_literal: true

require 'open3'

module RHDL
  module Examples
    module SPARC64
      module Integration
        module Toolchain
          MC_FLAGS = %w[-triple=sparcv9-unknown-none-elf -filetype=obj].freeze

          module_function

          def which(cmd)
            ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |path|
              executable = File.join(path, cmd)
              next unless File.file?(executable) && File.executable?(executable)
              next if block_given? && !yield(executable)

              return executable
            end
            nil
          end

          def require_tool!(cmd)
            which(cmd) || raise("required tool not found on PATH: #{cmd}")
          end

          def llvm_mc
            # CIRCT distributions can include a host-only llvm-mc ahead of
            # system LLVM. Probe the same target and object format we build.
            assembler = which('llvm-mc') do |path|
              _, status = Open3.capture2e(path, *MC_FLAGS, '-o', File::NULL, '-', stdin_data: "  nop\n")
              status.success?
            rescue Errno::ENOENT, Errno::EACCES, Errno::ENOEXEC
              false
            end
            assembler || raise('llvm-mc with SPARCV9 target support is required on PATH')
          end

          def llvm_objcopy
            require_tool!('llvm-objcopy')
          end

          def ld_lld
            require_tool!('ld.lld')
          end

          def verilator
            require_tool!('verilator')
          end

          def firtool
            require_tool!('firtool')
          end
        end
      end
    end
  end
end
