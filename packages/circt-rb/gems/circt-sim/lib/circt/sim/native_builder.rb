# frozen_string_literal: true

require 'circt/version'
require 'fileutils'
require 'rbconfig'
require 'rubygems'
require 'tempfile'

module CIRCT
  # Explicit installation step for the native engines distributed as source.
  # Do not load a simulator here. Each loader probes its libraries on require.
  class NativeBuilder
    FAMILIES = { 'rust' => 'ir', 'gates' => 'netlist' }.freeze
    ENGINES = %w[interpreter jit compiler].freeze
    USAGE = <<~HELP.freeze
      Usage: circt-native build <rust|gates> [interpreter|jit|compiler|all]

      Build an installed circt-sim-rust or circt-sim-gates engine using Cargo.
      The default engine is interpreter. A Rust toolchain is required.
    HELP

    def self.run(args)
      if [%w[--help], %w[-h]].include?(args)
        puts USAGE
        return 0
      end

      command, family, engine = args
      engine ||= 'interpreter'
      unless args.size.between?(2, 3) && command == 'build' && FAMILIES.key?(family) &&
             (engine == 'all' || ENGINES.include?(engine))
        warn USAGE
        return 2
      end

      builder = new(family)
      (engine == 'all' ? ENGINES : [engine]).each { |name| builder.build(name) }
      0
    rescue Gem::LoadError
      warn "Install circt-sim-#{family} version #{VERSION} before building #{family} engines."
      1
    rescue SystemCallError, RuntimeError => e
      warn "circt-native: #{e.message}"
      1
    end

    def initialize(family)
      @prefix = FAMILIES.fetch(family)
      gem_dir = Gem::Specification.find_by_name("circt-sim-#{family}", "= #{VERSION}").full_gem_path
      @root = File.join(gem_dir, 'lib/rhdl/sim/native', @prefix)
    end

    def build(engine)
      raise ArgumentError, "Unknown engine #{engine}" unless ENGINES.include?(engine)

      name = "#{@prefix}_#{engine}"
      dir = File.join(@root, name)
      target = File.join(dir, 'target')
      # Pin the release location even when the developer normally shares a
      # different CARGO_TARGET_DIR. Each installed gem owns its own artifacts.
      ok = system({ 'CARGO_BUILD_TARGET' => nil }, 'cargo', 'build', '--release', '--locked', '--lib',
                  '--target-dir', target, chdir: dir)
      raise 'Cargo is required. Install Rust and add cargo to PATH.' if ok.nil?
      raise "Cargo failed to build #{name}" unless ok

      prefix, suffix = case RbConfig::CONFIG['host_os']
                       when /darwin/ then %w[lib dylib]
                       when /mswin|mingw/ then ['', 'dll']
                       else %w[lib so]
                       end
      library = File.join(target, 'release', "#{prefix}#{name}.#{suffix}")
      raise "Cargo did not create #{library}" unless File.file?(library)

      # The IR loader prefers Cargo's release output. The gate loader looks
      # exclusively in lib/ and expects an unprefixed filename.
      library = stage(library, File.join(dir, 'lib', "#{name}.#{suffix}")) if @prefix == 'netlist'
      puts "Built #{library}"
    end

    private

    def stage(source, destination)
      dir = File.dirname(destination)
      FileUtils.mkdir_p(dir)
      Tempfile.create('circt-native-', dir) do |file|
        file.close
        FileUtils.copy_file(source, file.path, true)
        File.rename(file.path, destination)
      end
      destination
    end
  end
end
