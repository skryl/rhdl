# frozen_string_literal: true

# Validate the contracts without loading the compiler or a sibling checkout.
# The integration test in artifacts.rb additionally checks live compiler output.
require 'json'
require 'json-schema'

def validate(name, valid, *invalid)
  path = File.expand_path("../schemas/#{name}.schema.json", __dir__)
  schema = JSON.parse(File.read(path))
  JSON::Validator.validate!(schema, valid, validate_schema: true)
  invalid.each do |sample|
    raise "#{name} accepted #{sample.inspect}" if JSON::Validator.validate(schema, sample)
  end
end

counter = { 'format' => 'circt.conformance.counter.v1', 'cases' => [{ 'bits' => 1, 'counts' => [1, 0] }] }
validate('counter', counter, counter.merge('format' => 'unknown'), counter.merge('cases' => []),
         counter.merge('cases' => [{ 'bits' => 0, 'counts' => [0] }]))

digest = 'a' * 64
port = { 'name' => 'q', 'direction' => 'out', 'type' => 'i8', 'width' => 8 }
manifest = {
  'abi' => 1, 'backend' => 'interpreter', 'target' => 'wasm32-unknown-unknown', 'circt' => 'firtool-1.143.0',
  'profile' => 'hw-comb-seq-1', 'top' => 'Reg8', 'ports' => [port], 'capabilities' => ['signals'],
  'tools' => {}, 'options' => {}, 'file' => 'model.rhdp', 'model_id' => digest, 'fingerprint' => digest,
  'mlir_sha256' => digest, 'sha256' => digest, 'manifest_sha256' => digest
}
validate('model', manifest, manifest.merge('file' => '../model.rhdp'), manifest.merge('source_sha256' => 'bad'),
         manifest.merge('ports' => [port.merge('width' => 0)]), manifest.reject { |key, _| key == 'abi' })

operation = { 'kind' => 'seq.compreg', 'operands' => [1, 0], 'results' => [[2, 'i8', 8]],
              'origins' => [{ 'file' => 'reg.sv', 'line' => 4, 'column' => 5 }] }
map = { 'version' => 1, 'fingerprint' => digest, 'top' => 'Reg8', 'files' => { 'reg.sv' => digest },
        'operations' => { 'reg' => operation }, 'signals' => { 'q' => ['reg'] } }
validate('source-map', map, map.merge('signals' => { 'q' => [0] }),
         map.merge('operations' => { 'reg' => operation.merge('results' => [[2, 'i8']]) }))

plan = JSON.parse(File.read(File.expand_path('../runtime-plan.json', __dir__)))
raise 'Unexpected plan envelope' unless plan.values_at('magic', 'version', 'endianness') == ['RHDP', 1, 'little']

offset = 0
fields = plan.fetch('layout').map do |field|
  raise "Wrong field offset at #{field.inspect}" unless field.fetch('offset') == offset

  offset += field.fetch('bytes')
  [field.fetch('field'), field.fetch('bytes')]
end
expected = [['magic', 4], ['version', 4], ['payload_length', 4], ['model_id', 32],
            ['sha256_of_first_44_bytes_and_payload', 32]]
raise 'Wrong header layout' unless fields == expected && plan.fetch('header_bytes') == offset
raise 'Wrong plan size limit' unless plan.fetch('max_payload_bytes') == 512 * 1024 * 1024

puts 'Validated all three schemas and the Rust execution plan envelope.'
