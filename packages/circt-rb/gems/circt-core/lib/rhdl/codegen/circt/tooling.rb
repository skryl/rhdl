# frozen_string_literal: true

require 'open3'
require 'shellwords'
require 'fileutils'
require_relative 'arcilator_presets'
require_relative 'import_cleanup'
require_relative 'host'
require_relative 'verifier'

module RHDL
  module Codegen
    module CIRCT
      module Tooling
        module_function

        DEFAULT_VERILOG_IMPORT_TOOL = 'circt-verilog'
        DEFAULT_CIRCT_VERILOG_IMPORT_MODE = '--ir-hw'
        DEFAULT_CIRCT_VERILOG_IMPORT_PASSES = ['--detect-memories'].freeze
        DEFAULT_VERILOG_EXPORT_TOOL = 'firtool'
        DEFAULT_FIRTOOL_LOWERING_OPTIONS = 'disallowMuxInlining,disallowPortDeclSharing,disallowLocalVariables,locationInfoStyle=none,omitVersionComment'
        DEFAULT_VHDL_IMPORT_TOOL = 'ghdl'
        DEFAULT_ARC_FLATTEN_PIPELINE = 'builtin.module(hw-flatten-modules{hw-inline-public hw-inline-with-state})'
        DEFAULT_ARC_CLEANUP_PASSES = ['--canonicalize', '--cse'].freeze
        DEFAULT_ARC_PREP_INCLUDE_STEPS = %i[strip_dbg normalize_core flatten canonicalize to_arc].freeze
        DEFAULT_ARCILATOR_SPLIT_FUNCS_THRESHOLD = 100
        ARC_SOURCES = [__FILE__, *Host::SOURCES, File.join(__dir__, 'host.rb'),
                       File.join(__dir__, 'arcilator_presets.rb')].freeze
        DEFAULT_ARC_INPUT_SYNTAX_CLEANUP_PASSES = [
          '--llhd-sig2reg',
          '--canonicalize',
          '--llhd-lower-processes',
          '--llhd-wrap-procedural-ops',
          '--llhd-inline-calls',
          '--llhd-hoist-signals',
          '--llhd-remove-control-flow',
          '--llhd-mem2reg',
          '--llhd-deseq',
          '--llhd-sig2reg',
          '--canonicalize'
        ].freeze
        VALID_ARC_INPUT_CLEANUP_MODES = %i[semantic llhd_only syntax_only].freeze
        VALID_ARC_PREP_INCLUDE_STEPS = (DEFAULT_ARC_PREP_INCLUDE_STEPS + [:cannonicalize]).freeze

        def circt_verilog_import_args(extra_args: [])
          args = Array(extra_args).dup
          modes = args.select { |arg| arg.to_s.start_with?('--ir-') }
          unless modes.empty? || modes == [DEFAULT_CIRCT_VERILOG_IMPORT_MODE]
            raise ArgumentError, 'Verilog import requires a single --ir-hw core IR output'
          end
          args.unshift(DEFAULT_CIRCT_VERILOG_IMPORT_MODE) if modes.empty?
          DEFAULT_CIRCT_VERILOG_IMPORT_PASSES.reverse_each do |default_arg|
            args.unshift(default_arg) unless args.include?(default_arg)
          end
          args
        end

        def circt_verilog_import_command(verilog_path:, tool: DEFAULT_VERILOG_IMPORT_TOOL, extra_args: [])
          [tool] + circt_verilog_import_args(extra_args: extra_args) + [verilog_path.to_s]
        end

        def circt_verilog_import_command_string(verilog_path:, tool: DEFAULT_VERILOG_IMPORT_TOOL, extra_args: [])
          shell_join(circt_verilog_import_command(verilog_path: verilog_path, tool: tool, extra_args: extra_args))
        end

        def arcilator_command(mlir_path:, state_file:, out_path:, extra_args: [])
          args = Array(extra_args).dup
          split_arg = "--split-funcs-threshold=#{DEFAULT_ARCILATOR_SPLIT_FUNCS_THRESHOLD}"
          unless args.any? { |arg| arg.to_s.start_with?('--split-funcs-threshold=') }
            args.unshift(split_arg)
          end
          ['arcilator', mlir_path.to_s] + args + ["--state-file=#{state_file}", '-o', out_path.to_s]
        end

        def arcilator_command!(**args)
          Verifier.require_tool!('arcilator')
          arcilator_command(**args)
        end

        def arcilator_command_string(mlir_path:, state_file:, out_path:, extra_args: [])
          shell_join(arcilator_command(mlir_path: mlir_path, state_file: state_file, out_path: out_path, extra_args: extra_args))
        end

        def verilog_to_circt_mlir(verilog_path:, out_path:, tool: DEFAULT_VERILOG_IMPORT_TOOL, extra_args: [])
          cmd, preflight_error = verilog_import_command(
            tool: tool,
            verilog_path: verilog_path,
            out_path: out_path,
            extra_args: extra_args
          )
          return failed_result(tool: tool, out_path: out_path, cmd: cmd, stderr: preflight_error) if preflight_error

          result = import_verilog_with_initializers(tool: tool, cmd: cmd, out_path: out_path)
          if result[:success]
            FileUtils.mkdir_p(File.dirname(out_path.to_s))
            File.write(out_path, result.fetch(:stdout))
          end
          result
        end

        # Run the pinned LLHD prefix separately. Register inference exposes
        # the relationship between a signal and its state for just one pass
        # boundary, before canonicalization can fold either one away.
        def import_verilog_with_initializers(tool:, cmd:, out_path:)
          commands = []
          messages = []
          stage = lambda do |args, input = nil|
            step = run_external_command(tool: args.first, cmd: args, out_path: out_path, stdin_data: input)
            commands << step[:command]
            messages << step[:stderr]
            step.merge(command: commands.join(' | '), stderr: messages.join)
          end

          parse = cmd.map { |arg| arg == DEFAULT_CIRCT_VERILOG_IMPORT_MODE ? '--ir-moore' : arg }
          input = stage.call(parse)
          return input unless input[:success]

          data = input.fetch(:stdout)
          llhd = Host.materialize_initializers(data)
          if llhd
            host_command = ->(operation) { shell_join([Host.executable(operation), operation]) }
            commands << host_command.call('materialize-initializers')
            wrapped = stage.call(%w[circt-opt --llhd-wrap-procedural-ops --emit-bytecode], llhd)
            return wrapped unless wrapped[:success]

            commands << host_command.call('lower-scf')
            flow = Host.lower_scf(wrapped.fetch(:stdout))
            passes = %w[circt-opt --llhd-inline-calls --symbol-dce]
            passes << '--sroa' if cmd.include?('--sroa')
            passes += %w[--llhd-mem2reg --llhd-hoist-signals --llhd-deseq --emit-bytecode]
            inferred = stage.call(passes, flow)
            return inferred unless inferred[:success]

            commands << host_command.call('attach-presets')
            data = Host.attach_presets(inferred.fetch(:stdout))
          end
          flags = cmd.select { |arg| arg.to_s.match?(/\A--(?:detect-memories|sroa|mlir-.*)(?:=|\z)/) }
          flags.delete('--sroa') if llhd
          stage.call([tool, '--format=mlir', DEFAULT_CIRCT_VERILOG_IMPORT_MODE, *flags, '-'], data)
        rescue RuntimeError, ArgumentError => error
          failed_result(tool: tool, cmd: cmd, out_path: out_path, stderr: [*messages, error.message].join)
            .merge(command: commands.join(' | '))
        end

        def prepare_arc_mlir_from_verilog(verilog_path:, work_dir:, tool: DEFAULT_VERILOG_IMPORT_TOOL, stub_modules: [],
                                          cleanup_mode: :semantic)
          FileUtils.mkdir_p(work_dir)

          core_path = stage_artifact_path(work_dir: work_dir, base_name: 'import', step: 1, suffix: 'core.mlir')
          import = verilog_to_circt_mlir(verilog_path: verilog_path, out_path: core_path, tool: tool)
          return prepare_arc_failure(import: import, work_dir: work_dir) unless import[:success]

          prepare_arc_mlir_from_circt_mlir(
            mlir_path: core_path,
            work_dir: work_dir,
            base_name: 'import',
            stub_modules: stub_modules,
            cleanup_mode: cleanup_mode,
            stage_index_offset: 1
          ).merge(import: import, core_mlir_path: core_path)
        end

        def prepare_arc_mlir_from_circt_mlir(mlir_path:, work_dir:, base_name: 'import', top: nil, strict: false,
                                             extern_modules: [], stub_modules: [], cleanup_mode: :semantic,
                                             stage_index_offset: 0, include: DEFAULT_ARC_PREP_INCLUDE_STEPS)
          FileUtils.mkdir_p(work_dir)

          cleanup_mode = normalize_arc_input_cleanup_mode(cleanup_mode)
          include_steps = normalize_arc_prep_include_steps(include)
          source_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 1, suffix: 'input.core.mlir')
          dbg_stripped_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 2, suffix: 'dbg_stripped.core.mlir')
          normalized_core_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 3, suffix: 'prepared.normalized.core.mlir')
          hwseq_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 4, suffix: 'hwseq.mlir')
          flattened_hwseq_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 5, suffix: 'flattened.hwseq.mlir')
          flattened_cleaned_hwseq_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 6, suffix: 'flattened.cleaned.hwseq.mlir')
          arc_mlir_path = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 7, suffix: 'arc.mlir')

          text = File.read(mlir_path)
          File.write(source_mlir_path, text)
          current_path = source_mlir_path
          current_text = text

          normalize = skipped_stage_result(tool: 'circt-normalize', out_path: normalized_core_mlir_path)
          transform = skipped_transform_result(current_text)
          flatten = skipped_stage_result(tool: 'circt-opt', out_path: flattened_hwseq_mlir_path)
          flatten_cleanup = skipped_stage_result(tool: 'circt-opt', out_path: flattened_cleaned_hwseq_mlir_path)
          arc = skipped_stage_result(tool: 'circt-opt', out_path: arc_mlir_path)

          if include_steps.include?(:strip_dbg)
            File.write(dbg_stripped_mlir_path, current_text)
            strip_dbg_ops!(dbg_stripped_mlir_path)
            current_path = dbg_stripped_mlir_path
            current_text = File.read(current_path)
          else
            dbg_stripped_mlir_path = nil
          end

          if include_steps.include?(:normalize_core)
            normalize =
              case cleanup_mode
              when :semantic, :llhd_only
                compatibility = cleanup_mode == :llhd_only || Array(stub_modules).any? || Array(extern_modules).any?
                begin
                  if compatibility
                    if cleanup_mode == :semantic && current_text.include?('llhd.')
                      current_text = lower_core_control_flow(current_path)
                    end
                    cleaned_text = cleanup_imported_core_mlir_text(
                      current_text, top: top, strict: strict, extern_modules: extern_modules,
                      stub_modules: stub_modules, llhd_only: cleanup_mode == :llhd_only
                    )
                  else
                    cleaned_text, passes = Compiler.normalize(current_path)
                  end
                rescue RuntimeError, ArgumentError => e
                  failure = failed_result(tool: 'circt-opt', cmd: core_control_flow_command(current_path),
                                          out_path: normalized_core_mlir_path, stderr: e.message)
                  return prepare_arc_failure(normalize: failure, work_dir: work_dir)
                end
                File.write(normalized_core_mlir_path, cleaned_text)
                {
                  success: true,
                  command: nil,
                  stdout: '',
                  stderr: '',
                  output_path: normalized_core_mlir_path,
                  passes: passes || [],
                  tool: compatibility ? "compatibility-#{cleanup_mode}" : 'circt-normalize'
                }
              when :syntax_only
                syntax_only_arc_input_cleanup!(
                  input_path: current_path,
                  output_path: normalized_core_mlir_path,
                  stub_modules: stub_modules
                )
              end
            return prepare_arc_failure(normalize: normalize, work_dir: work_dir) unless normalize[:success]

            current_path = normalize.fetch(:output_path)
            current_text = File.read(current_path)

            if current_text.include?('llhd.')
              failure = normalize.merge(success: false, stderr: 'CIRCT core normalization left unsupported LLHD operations')
              return prepare_arc_failure(normalize: failure, work_dir: work_dir)
            end
            transform = {
              success: true,
              output_text: current_text,
              transformed_modules: module_names_from_core_mlir(current_text),
              unsupported_modules: []
            }
            File.write(hwseq_mlir_path, transform.fetch(:output_text))
            current_path = hwseq_mlir_path
            current_text = transform.fetch(:output_text)
          else
            normalized_core_mlir_path = nil
            hwseq_mlir_path = nil
          end

          if include_steps.include?(:flatten)
            flatten = flatten_hwseq_for_arc(
              hwseq_mlir_path: current_path, output_path: flattened_hwseq_mlir_path,
              work_dir: work_dir, base_name: base_name
            )
            current_path = flattened_hwseq_mlir_path if flatten[:success]
          else
            flattened_hwseq_mlir_path = nil
          end

          if include_steps.include?(:canonicalize) && flatten[:success]
            flatten_cleanup = cleanup_flattened_hwseq_for_arc(
              flattened_hwseq_mlir_path: current_path, output_path: flattened_cleaned_hwseq_mlir_path,
              work_dir: work_dir, base_name: base_name
            )
            current_path = flattened_cleaned_hwseq_mlir_path if flatten_cleanup[:success]
          else
            flattened_cleaned_hwseq_mlir_path = nil
          end

          if include_steps.include?(:to_arc) && flatten[:success] && flatten_cleanup[:success]
            arc = run_external_command(
              tool: 'circt-opt', cmd: arc_convert_command(input_path: current_path, output_path: arc_mlir_path),
              out_path: arc_mlir_path
            )
          else
            arc_mlir_path = nil
          end

          {
            success: [normalize, flatten, flatten_cleanup, arc].all? { |stage| stage[:success] },
            import: nil,
            normalize: normalize,
            transform: transform,
            flatten: flatten,
            flatten_cleanup: flatten_cleanup,
            canonicalize: flatten_cleanup,
            arc: arc,
            core_mlir_path: mlir_path,
            source_mlir_path: source_mlir_path,
            dbg_stripped_mlir_path: dbg_stripped_mlir_path && File.file?(dbg_stripped_mlir_path) ? dbg_stripped_mlir_path : nil,
            normalized_core_mlir_path: normalized_core_mlir_path && File.file?(normalized_core_mlir_path) ? normalized_core_mlir_path : nil,
            hwseq_mlir_path: hwseq_mlir_path && File.file?(hwseq_mlir_path) ? hwseq_mlir_path : nil,
            flattened_hwseq_mlir_path: flattened_hwseq_mlir_path && File.file?(flattened_hwseq_mlir_path) ? flattened_hwseq_mlir_path : nil,
            flattened_cleaned_hwseq_mlir_path: flattened_cleaned_hwseq_mlir_path && File.file?(flattened_cleaned_hwseq_mlir_path) ? flattened_cleaned_hwseq_mlir_path : nil,
            arc_mlir_path: arc_mlir_path && File.file?(arc_mlir_path) ? arc_mlir_path : nil,
            transformed_modules: transform.fetch(:transformed_modules),
            unsupported_modules: transform.fetch(:unsupported_modules),
            include_steps: include_steps
          }
        end

        def prepare_arcilator_input_from_circt_mlir(mlir_path:, work_dir:, base_name: 'import', top: nil, strict: false,
                                                    extern_modules: [], stub_modules: [], cleanup_mode: :semantic, stage_index_offset: 0)
          # Arcilator lowers HW/Seq directly. Running convert-to-arcs first
          # can misidentify register feedback as a combinational loop.
          prepared = prepare_arc_mlir_from_circt_mlir(
            mlir_path: mlir_path,
            work_dir: work_dir,
            base_name: base_name,
            top: top,
            strict: strict,
            extern_modules: extern_modules,
            stub_modules: stub_modules,
            cleanup_mode: cleanup_mode,
            stage_index_offset: stage_index_offset,
            include: DEFAULT_ARC_PREP_INCLUDE_STEPS - [:to_arc]
          )

          input = preferred_arcilator_input_mlir_path(prepared)
          if prepared[:success] && input
            output = stage_artifact_path(work_dir: work_dir, base_name: base_name, step: stage_index_offset + 7,
                                         suffix: 'arcilator.hwseq.mlir')
            input = ArcilatorPresets.prepare(input, output)
          end
          prepared.merge(arcilator_input_mlir_path: input)
        end

        def arcilator_input_path!(prepared)
          unless prepared[:success]
            failure = %i[import normalize transform flatten flatten_cleanup].filter_map { |key| prepared[key] }
              .find { |stage| !stage[:success] }
            raise "Arcilator input preparation failed:\n#{failure&.dig(:stderr)}"
          end

          prepared.fetch(:arcilator_input_mlir_path)
        end

        def preferred_arcilator_input_mlir_path(prepared)
          return nil unless prepared.is_a?(Hash)

          [
            prepared[:flattened_cleaned_hwseq_mlir_path],
            prepared[:flattened_hwseq_mlir_path],
            prepared[:hwseq_mlir_path],
            prepared[:arc_mlir_path]
          ].find { |path| path && File.file?(path) } ||
            prepared[:flattened_cleaned_hwseq_mlir_path] ||
            prepared[:arc_mlir_path] ||
            prepared[:flattened_hwseq_mlir_path] ||
            prepared[:hwseq_mlir_path]
        end

        def validate_verilog_export_tool!(tool)
          return if tool_basename(tool) == DEFAULT_VERILOG_EXPORT_TOOL

          raise ArgumentError, 'Verilog export requires firtool from the pinned CIRCT release'
        end

        def circt_mlir_to_verilog(mlir_path:, out_path:, tool: DEFAULT_VERILOG_EXPORT_TOOL, extra_args: [], input_format: nil, split: false)
          begin
            validate_verilog_export_tool!(tool)
          rescue ArgumentError => e
            return failed_result(tool: tool, out_path: out_path, cmd: [tool], stderr: e.message)
          end

          cmd = mlir_export_command(
            tool: tool,
            mlir_path: mlir_path,
            out_path: out_path,
            extra_args: extra_args,
            input_format: input_format,
            split: split
          )
          run_external_command(tool: tool, cmd: cmd, out_path: out_path)
        end

        def ghdl_analyze(vhdl_path:, workdir:, std: '08', work: 'work', tool: DEFAULT_VHDL_IMPORT_TOOL, extra_args: [])
          cmd = [
            tool,
            '-a',
            "--std=#{std}",
            "--workdir=#{workdir}",
            "--work=#{work}",
            "-P#{workdir}"
          ] + Array(extra_args) + [vhdl_path.to_s]
          run_external_command(tool: tool, cmd: cmd, out_path: vhdl_path.to_s)
        end

        def ghdl_synth_to_verilog(entity:, out_path:, workdir:, std: '08', work: 'work', tool: DEFAULT_VHDL_IMPORT_TOOL, extra_args: [])
          cmd = [
            tool,
            '--synth',
            "--std=#{std}",
            "--workdir=#{workdir}",
            "--work=#{work}",
            "-P#{workdir}"
          ] + Array(extra_args) + ['--out=verilog', entity.to_s]
          stdout, stderr, status = Open3.capture3(*cmd)
          File.write(out_path, stdout) if status.success?
          {
            success: status.success?,
            command: shell_join(cmd),
            stdout: stdout,
            stderr: stderr,
            output_path: out_path.to_s,
            tool: tool
          }
        rescue Errno::ENOENT
          failed_result(tool: tool, out_path: out_path, cmd: cmd, stderr: "Tool not found: #{tool}")
        end

        def verilog_import_command(tool:, verilog_path:, out_path:, extra_args:)
          case tool_basename(tool)
          when 'circt-verilog'
            [circt_verilog_import_command(verilog_path: verilog_path, tool: tool, extra_args: extra_args), nil]
          else
            cmd = [tool] + Array(extra_args) + [verilog_path.to_s]
            [cmd, "Tool '#{tool}' is not supported for Verilog import in this flow. Verilog import requires circt-verilog."]
          end
        end

        def mlir_export_command(tool:, mlir_path:, out_path:, extra_args:, input_format:, split: false)
          args = Array(extra_args)
          unless args.any? { |arg| arg.to_s.start_with?('--format=') }
            args = ["--format=#{input_format || 'mlir'}"] + args
          end
          unless args.any? { |arg| arg.to_s.start_with?('--lowering-options=') }
            args = ["--lowering-options=#{DEFAULT_FIRTOOL_LOWERING_OPTIONS}"] + args
          end
          output_mode = split ? '--split-verilog' : '--verilog'
          [tool, mlir_path.to_s, output_mode, '-o', out_path.to_s] + args
        end

        def tool_basename(tool)
          File.basename(tool.to_s.strip)
        end

        def strip_dbg_ops!(path)
          return unless File.file?(path)

          text = File.read(path)
          stripped = text.each_line.reject { |line| line.strip.start_with?('dbg.') }.join
          File.write(path, stripped) unless stripped == text
        end

        def prepare_arc_failure(import: nil, normalize: nil, work_dir:)
          {
            success: false,
            import: import,
            normalize: normalize,
            transform: {
              success: false,
              output_text: nil,
              transformed_modules: [],
              unsupported_modules: []
            },
            flatten: nil,
            arc: nil,
            core_mlir_path: import && import[:output_path],
            source_mlir_path: stage_artifact_path(work_dir: work_dir, base_name: 'import', step: 1, suffix: 'input.core.mlir'),
            dbg_stripped_mlir_path: nil,
            normalized_core_mlir_path: normalize && normalize[:output_path],
            hwseq_mlir_path: stage_artifact_path(work_dir: work_dir, base_name: 'import', step: 4, suffix: 'hwseq.mlir'),
            flattened_hwseq_mlir_path: nil,
            flattened_cleaned_hwseq_mlir_path: nil,
            arc_mlir_path: nil,
            transformed_modules: [],
            unsupported_modules: []
          }
        end

        def cleanup_imported_core_mlir_text(text, top:, strict:, extern_modules:, stub_modules:, llhd_only: false)
          needs_cleanup = text.include?('llhd.') || Array(stub_modules).any?
          return text unless needs_cleanup

          cleanup = RHDL::Codegen::CIRCT::ImportCleanup.cleanup_imported_core_mlir(
            text,
            strict: strict,
            top: top,
            extern_modules: Array(extern_modules).map(&:to_s),
            stub_modules: stub_modules,
            llhd_only: llhd_only
          )
          raise RuntimeError, 'Imported CIRCT core cleanup failed during ARC preparation' unless cleanup.success?

          cleanup.cleaned_text
        end

        def finalize_arc_mlir_for_arcilator!(arc_mlir_path:, check_paths: [], output_path: nil)
          Array(check_paths).compact.each do |path|
            next unless File.file?(path)

            text = File.read(path)
            next unless text.include?('llhd.')

            raise RuntimeError, "ARC preparation left LLHD operations in #{path}"
          end

          finalized_path = output_path || finalized_arc_mlir_path(arc_mlir_path)
          FileUtils.mkdir_p(File.dirname(finalized_path))
          FileUtils.cp(arc_mlir_path, finalized_path) unless File.expand_path(finalized_path) == File.expand_path(arc_mlir_path)
          strip_dbg_ops!(finalized_path)
          finalized_path
        end

        def normalize_arc_input_cleanup_mode(mode)
          normalized = (mode || :semantic).to_sym
          return normalized if VALID_ARC_INPUT_CLEANUP_MODES.include?(normalized)

          raise ArgumentError,
                "Unsupported ARC input cleanup mode #{mode.inspect}. Use :semantic, :llhd_only, or :syntax_only."
        end

        def normalize_arc_prep_include_steps(include_steps)
          steps = Array(include_steps).map(&:to_sym).map { |step| step == :cannonicalize ? :canonicalize : step }
          invalid = steps - DEFAULT_ARC_PREP_INCLUDE_STEPS
          return steps.freeze if invalid.empty?

          raise ArgumentError,
                "Unsupported ARC prep include step(s) #{invalid.inspect}. Use any of: #{DEFAULT_ARC_PREP_INCLUDE_STEPS.join(', ')}"
        end

        def skipped_stage_result(tool:, out_path:)
          {
            success: true,
            skipped: true,
            command: nil,
            stdout: '',
            stderr: '',
            output_path: out_path.to_s,
            tool: tool
          }
        end

        def skipped_transform_result(text)
          {
            success: true,
            skipped: true,
            output_text: text,
            transformed_modules: module_names_from_core_mlir(text),
            unsupported_modules: []
          }
        end

        def syntax_only_arc_input_cleanup!(input_path:, output_path:, stub_modules:)
          if Array(stub_modules).any?
            return failed_result(
              tool: 'circt-opt',
              out_path: output_path,
              cmd: arc_input_syntax_cleanup_command(input_path: input_path, output_path: output_path),
              stderr: 'ARC syntax-only cleanup does not support stub_modules'
            )
          end

          text = File.read(input_path)
          unless text.include?('llhd.')
            FileUtils.mkdir_p(File.dirname(output_path.to_s))
            FileUtils.cp(input_path, output_path)
            return {
              success: true,
              command: nil,
              stdout: '',
              stderr: '',
              output_path: output_path.to_s,
              tool: 'circt-opt'
            }
          end

          run_external_command(
            tool: 'circt-opt',
            cmd: arc_input_syntax_cleanup_command(input_path: input_path, output_path: output_path),
            out_path: output_path
          )
        end

        def lower_core_control_flow(input_path, passes: nil)
          cmd = passes ? ['circt-opt', *passes, '--mlir-print-debuginfo', input_path.to_s] : core_control_flow_command(input_path)
          result = run_external_command(tool: 'circt-opt', cmd: cmd, out_path: '-')
          raise "CIRCT core normalization failed.\n#{result[:stderr]}" unless result[:success]

          result.fetch(:stdout)
        end

        def core_control_flow_command(input_path)
          ['circt-opt'] + DEFAULT_ARC_INPUT_SYNTAX_CLEANUP_PASSES + [input_path.to_s]
        end

        def arc_input_syntax_cleanup_command(input_path:, output_path:)
          core_control_flow_command(input_path) + ['-o', output_path.to_s]
        end

        def cleanup_flattened_hwseq_for_arc(flattened_hwseq_mlir_path:, output_path:, work_dir:, base_name:)
          run_external_command(
            tool: 'circt-opt',
            cmd: arc_cleanup_command(
              input_path: flattened_hwseq_mlir_path,
              output_path: output_path,
              work_dir: work_dir,
              base_name: base_name
            ),
            out_path: output_path
          )
        end

        def flatten_hwseq_for_arc(hwseq_mlir_path:, output_path:, work_dir:, base_name:)
          run_external_command(
            tool: 'circt-opt',
            cmd: arc_flatten_command(
              input_path: hwseq_mlir_path,
              output_path: output_path,
              work_dir: work_dir,
              base_name: base_name
            ),
            out_path: output_path
          )
        end

        def arc_flatten_command(input_path:, output_path:, work_dir:, base_name:)
          raise ArgumentError, 'flatten output path must stay inside the ARC prep work dir' unless output_path.to_s.start_with?(work_dir.to_s)
          basename = File.basename(output_path.to_s)
          expected_suffix = ".#{base_name}.flattened.hwseq.mlir"
          valid_flatten_name = basename == "#{base_name}.flattened.hwseq.mlir" || basename.end_with?(expected_suffix)
          raise ArgumentError, 'flatten output file must use the flattened hwseq naming convention' unless valid_flatten_name

          ['circt-opt', input_path, "--pass-pipeline=#{DEFAULT_ARC_FLATTEN_PIPELINE}", '-o', output_path]
        end

        def arc_cleanup_command(input_path:, output_path:, work_dir:, base_name:)
          raise ArgumentError, 'cleanup output path must stay inside the ARC prep work dir' unless output_path.to_s.start_with?(work_dir.to_s)
          basename = File.basename(output_path.to_s)
          expected_suffix = ".#{base_name}.flattened.cleaned.hwseq.mlir"
          valid_cleanup_name = basename == "#{base_name}.flattened.cleaned.hwseq.mlir" || basename.end_with?(expected_suffix)
          raise ArgumentError, 'cleanup output file must use the flattened cleanup naming convention' unless valid_cleanup_name || output_path.to_s == input_path.to_s

          ['circt-opt', input_path] + DEFAULT_ARC_CLEANUP_PASSES + ['-o', output_path]
        end

        def arc_convert_command(input_path:, output_path:)
          ['circt-opt', input_path, '--convert-to-arcs', '--arc-split-loops', '--arc-canonicalizer', '-o', output_path]
        end

        def stage_artifact_path(work_dir:, base_name:, step:, suffix:)
          File.join(work_dir, format('%02d.%s.%s', step, base_name, suffix))
        end

        def finalized_arc_mlir_path(arc_mlir_path)
          path = arc_mlir_path.to_s
          dir = File.dirname(path)
          name = File.basename(path)
          if (match = /\A(\d+)\.(.+)\.arc\.mlir\z/.match(name))
            return stage_artifact_path(
              work_dir: dir,
              base_name: match[2],
              step: match[1].to_i + 1,
              suffix: 'final.arc.mlir'
            )
          end

          File.join(dir, name.sub(/\.arc\.mlir\z/, '.final.arc.mlir'))
        end

        def module_names_from_core_mlir(text)
          text.to_s.scan(/^\s*(?:hw|sv)\.module\s+@([A-Za-z_$][A-Za-z0-9_$.]*)/).flatten.uniq
        end

        def run_external_command(tool:, cmd:, out_path:, stdin_data: nil)
          if %w[circt-opt circt-verilog firtool arcilator].include?(tool_basename(tool))
            begin
              Verifier.require_tool!(tool.to_s)
            rescue RuntimeError => e
              return failed_result(tool: tool, out_path: out_path, cmd: cmd, stderr: e.message)
            end
          end
          options = stdin_data ? { stdin_data: stdin_data } : {}
          stdout, stderr, status = Open3.capture3(*cmd, **options)
          {
            success: status.success?,
            command: shell_join(cmd),
            stdout: stdout,
            stderr: stderr,
            output_path: out_path.to_s,
            tool: tool
          }
        rescue Errno::ENOENT
          failed_result(tool: tool, out_path: out_path, cmd: cmd, stderr: "Tool not found: #{tool}")
        end

        def failed_result(tool:, out_path:, cmd:, stderr:)
          {
            success: false,
            command: shell_join(cmd),
            stdout: '',
            stderr: stderr,
            output_path: out_path.to_s,
            tool: tool
          }
        end

        def shell_join(cmd)
          cmd.map { |arg| Shellwords.escape(arg.to_s) }.join(' ')
        end
      end
    end
  end
end
