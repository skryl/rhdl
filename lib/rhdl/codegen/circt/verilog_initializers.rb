# frozen_string_literal: true

require 'set'

module RHDL
  module Codegen
    module CIRCT
      # In the pinned circt-verilog frontend a separate constant initial
      # assignment can become a permanent driver, even for a clocked register.
      # A declaration initializer keeps the register live, but the frontend
      # then loses its value. Carry that value into the corresponding firreg.
      # Work on preprocessed input only. The staged HDL stays independent.
      class VerilogInitializers
        IDENTIFIER = /[a-zA-Z_][a-zA-Z0-9_$]*/
        NUMBER = /(?:\d+'[bB][01_xXzZ]+|\d+'[hH][0-9a-fA-F_xXzZ]+|\d+'[dD][0-9_]+|\d[\d_]*)/
        DECLARATION = /\b(?:reg|logic)\s+(?:signed\s+)?(?:\[[^\]\n]+\]\s*)?(#{IDENTIFIER})(?:\s*=\s*(#{NUMBER}))?(?=\s*[,;)])/
        ASSIGNMENT = /(#{IDENTIFIER})\s*=\s*(#{NUMBER})\s*;/
        INITIAL = /\binitial\s+(?:begin\s+((?:#{ASSIGNMENT}\s*)+)end\b|#{ASSIGNMENT})/
        MODULE_BODY = /\bmodule\s+(#{IDENTIFIER})\b.*?\bendmodule\b/m

        RADIX = { 'b' => 2, 'd' => 10, 'h' => 16 }.freeze

        attr_reader :source

        def self.candidate?(path)
          File.file?(path) && File.foreach(path).any? do |line|
            line.include?('`include') || line.match?(/\binitial\b/) ||
              (line.include?('=') && line.match?(/\b(?:reg|logic)\b/))
          end
        end

        def initialize(preprocessed)
          @presets = {}
          @source = preprocessed.gsub(MODULE_BODY) { |body| prepare_module(body, Regexp.last_match(1)) }
          @changed = @source != preprocessed
        end

        def changed?
          @changed
        end

        def restore(mlir)
          return mlir if @presets.empty?

          presets = nil
          mlir.each_line.map do |line|
            if (mod = line.match(/\bhw\.module\s+(?:private\s+)?@([\w$]+)\(/))
              presets = @presets[mod[1]]
            elsif presets && line.include?(' = seq.firreg ')
              reg = line[/\bname = "([^"]+)"/, 1] || line[/^\s*%([\w$]+)/, 1]
              if (value = presets[reg]) && (width = line[/ : i(\d+)\s*$/, 1])
                bits = value & ((1 << width.to_i) - 1)
                line = line.sub(/(?= (?:\{|: i\d+))/, " preset 0x#{bits.to_s(16)}")
              end
            end
            line
          end.join
        end

        private

        def prepare_module(body, name)
          return body unless body.include?('initial') || body.match?(/\b(?:reg|logic)\b[^\n;]*=/)

          # firtool groups independent preset assignments in an initial block.
          # Require every statement to be a simple constant assignment. Leave
          # arrays, delays, control flow and unclocked constants intact.
          declarations = body.scan(DECLARATION).to_h
          clocked = body.scan(/\b(#{IDENTIFIER})\s*<=/).flatten.to_set
          aliases = body.scan(/\balways\s*@\s*\*\s*(#{IDENTIFIER})\s*=/).flatten.to_set
          standalone = {}
          cleaned = body.gsub(INITIAL) do |statement|
            assignments = statement.scan(ASSIGNMENT)
            next statement unless assignments.all? do |reg, _|
              declarations.key?(reg) && !declarations[reg] && (clocked.include?(reg) || aliases.include?(reg))
            end
            next statement if assignments.to_h.size != assignments.size

            standalone.merge!(assignments.to_h)
            ''
          end

          declarations.merge(standalone).each do |reg, literal|
            next unless literal && clocked.include?(reg)
            next if literal.match?(/[xz]/i)

            size, digits = literal.delete('_').downcase.split("'", 2)
            value = if digits
                      bits = Integer(digits[1..], RADIX.fetch(digits[0]))
                      width = Integer(size, 10)
                      width < bits.bit_length ? bits & ((1 << width) - 1) : bits
                    else
                      Integer(size, 10)
                    end
            (@presets[name] ||= {})[reg] = value
          end
          return cleaned if standalone.empty?

          cleaned.gsub(DECLARATION) do |decl|
            literal = standalone[Regexp.last_match(1)]
            literal ? "#{decl} = #{literal}" : decl
          end
        end
      end
    end
  end
end
