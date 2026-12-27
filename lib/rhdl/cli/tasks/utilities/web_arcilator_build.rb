# frozen_string_literal: true

module RHDL
  module CLI
    module Tasks
      # Common LLVM target and deterministic model metadata for the web backends.
      module WebArcilatorBuild
        def rewrite_llvm_ir_for_wasm32(ll_content)
          lines = ll_content.lines.map do |line|
            if line.start_with?('target datalayout')
              "target datalayout = \"e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-n32:64-S128-ni:1:10:20\"\n"
            elsif line.start_with?('target triple')
              "target triple = \"wasm32-unknown-unknown\"\n"
            elsif line.include?('i64') && line.include?('ptrtoint')
              # Convert i64 ptrtoint to i32 for wasm32 pointer size
              line.gsub(/ptrtoint\s+([^)]+)\s+to\s+i64/, 'ptrtoint \\1 to i32')
            else
              line
            end
          end
          # Arcilator emits these independent, named globals in hash order.
          # Sort only contiguous runs of model metadata, leaving all executable
          # code and other globals (including numbered symbols) in place.
          lines.chunk { |line| line.start_with?('@_arc_mod_name_', '@arcRuntimeModel_') }
               .map { |metadata, group| metadata ? group.sort : group }.join
        end
      end
    end
  end
end
