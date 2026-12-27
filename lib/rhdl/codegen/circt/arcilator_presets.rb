# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # Arcilator materializes seq.firreg presets as hw.constant, which accepts
      # integers only. Keep the canonical HW/Seq IR intact and bitcast just the
      # initialized array registers in Arcilator's private input.
      module ArcilatorPresets
        module_function

        ARRAY_REGISTER = %r{
          ^(?<indent>[ \t]*)(?<result>%\S+)\s=\sseq\.firreg\s(?<input>%\S+)
          (?<clock>\sclock\s%\S+(?:\ssym\s@(?:"(?:[^"\\]|\\.)*"|\S+))?)
          (?:(?<reset>\sreset\s(?:async|sync)\s%\S+,\s)(?<value>%\S+))?
          (?<preset>\spreset\s-?\d+)(?<attrs>\s\{.*\})?
          \s:\s(?<type>!hw\.(?:array<\d+x)+i\d+>+)(?<location>\sloc\(.*\))?$
        }x

        def prepare(input_path, output_path)
          return input_path unless File.foreach(input_path).any? { |line| line.include?(' preset ') && line.match?(ARRAY_REGISTER) }

          text = File.read(input_path)
          prefix = +'%rhdl_preset_'
          prefix << '_' while text.include?(prefix)
          index = 0
          packed = text.gsub(ARRAY_REGISTER) do
            register = Regexp.last_match
            token = "#{prefix}#{index}"
            index += 1
            pack_register(register, token)
          end
          File.write(output_path, packed)
          output_path
        end

        def pack_register(reg, token)
          type = reg[:type]
          bits = "i#{type.scan(/\d+/).map(&:to_i).reduce(:*)}"
          lines = ["#{token}_in = hw.bitcast #{reg[:input]} : (#{type}) -> #{bits}"]
          if reg[:reset]
            lines << "#{token}_reset = hw.bitcast #{reg[:value]} : (#{type}) -> #{bits}"
            reset = "#{reg[:reset]}#{token}_reset"
          end

          # seq.firreg infers the register name from its SSA result if absent.
          # Preserve that name for --observe-registers, including unnamed values.
          attrs = reg[:attrs].to_s
          unless attrs.match?(/[{,]\s*name\s*=/)
            name = reg[:result].delete_prefix('%')
            name = '' if name.match?(/\A\d+\z/)
            entry = %(name = "#{name}")
            attrs = attrs.empty? ? " {#{entry}}" : attrs.sub('{', "{#{entry}, ")
          end
          lines << "#{token} = seq.firreg #{token}_in#{reg[:clock]}#{reset}#{reg[:preset]}#{attrs} : #{bits}#{reg[:location]}"
          lines << "#{reg[:result]} = hw.bitcast #{token} : (#{bits}) -> #{type}"
          lines.map { |line| "#{reg[:indent]}#{line}" }.join("\n")
        end
      end
    end
  end
end
