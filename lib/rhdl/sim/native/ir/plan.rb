# frozen_string_literal: true

require 'digest/sha2'

module RHDL
  module Sim
    module Native
      module IR
        # Immutable Rust execution image. Compilation is the only method here
        # which needs the CIRCT toolchain. Loading uses just the standard library.
        class Plan
          MAGIC = 'RHDP'.b.freeze
          VERSION = 1
          HEADER_SIZE = 76
          MAX_BYTES = 512 * 1024 * 1024
          attr_reader :bytes, :model_id
          private_class_method :new

          def self.compile(design, backend:, target: RUBY_PLATFORM, model_id: nil)
            require_relative 'plan_encoder'
            require_relative '../../../codegen/circt/typed_view'
            id = model_id || design.model_key(backend, target: target, abi: VERSION)
            model = RHDL::Codegen::CIRCT::TypedView.lower(design.executable!)
            payload = PlanEncoder.new.encode(model)
            raise ArgumentError, 'Rust plan exceeds maximum size' if payload.bytesize > MAX_BYTES

            key = [id].pack('H*')
            header = MAGIC + [VERSION, payload.bytesize].pack('V2') + key
            checksum = Digest::SHA256.new.update(header).update(payload).digest
            new((header << checksum << payload).freeze, id.freeze)
          end

          def self.load(bytes, model_id: nil)
            raise ArgumentError, 'Invalid Rust plan' unless bytes.is_a?(String) && bytes.start_with?(MAGIC)
            raise ArgumentError, 'Truncated Rust plan' if bytes.bytesize < HEADER_SIZE

            version, size = bytes.unpack('V2', offset: 4)
            raise ArgumentError, "Unsupported Rust plan version #{version}" unless version == VERSION
            raise ArgumentError, 'Invalid Rust plan size' unless size <= MAX_BYTES && size == bytes.bytesize - HEADER_SIZE

            id = bytes.byteslice(12, 32).unpack1('H*')
            raise ArgumentError, 'Rust plan model ID mismatch' if model_id && model_id != id

            hash = Digest::SHA256.new.update(bytes.byteslice(0, 44)).update(bytes.byteslice(HEADER_SIZE..))
            raise ArgumentError, 'Corrupt Rust plan' unless hash.digest == bytes.byteslice(44, 32)

            immutable = bytes.frozen? && bytes.encoding == Encoding::BINARY ? bytes : bytes.b.freeze
            new(immutable, id.freeze)
          end

          def initialize(bytes, id)
            @bytes = bytes
            @model_id = id
            freeze
          end
        end
      end
    end
  end
end
