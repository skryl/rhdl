# frozen_string_literal: true

require 'json'
require 'json-schema'
require 'tmpdir'
require 'circt/components'
require 'circt/sim/rust'

def schema(name)
  JSON.parse(File.read(File.join(__dir__, '..', 'schemas', "#{name}.schema.json")))
end

def check(schema, valid, invalid)
  JSON::Validator.validate!(schema, valid, validate_schema: true)
  invalid.each do |sample|
    raise 'Invalid artifact accepted' if JSON::Validator.validate(schema, sample)
  end
end

counter = JSON.parse(File.read(File.join(__dir__, '../../circt-conformance/counter.json')))
check(schema('counter'), counter, [counter.merge('cases' => []), counter.merge('format' => 'unknown')])

# Use live compiler and model output. Checking a hand-written JSON fixture would
# miss protocol drift between the model builder and external implementations.
design = CIRCT.compile(CIRCT::HDL::HalfAdder, frontend: :ruby)
Dir.mktmpdir do |cache|
  [false, true].each do |debug|
    model = CIRCT::Backends.default.build(design, backend: :interpreter, cache: cache, debug: debug)
    manifest = model.manifest
    check(schema('model'), manifest, [
      manifest.merge('abi' => 0), manifest.merge('file' => '../model.rhdp'),
      manifest.merge('sha256' => 'bad'), manifest.merge('ports' => [{ 'name' => 'a' }])
    ])
    raise 'Missing or unexpected source map' unless manifest.key?('source_sha256') == debug

    plan = CIRCT::Sim::Native::IR::Plan.load(File.binread(model.path), model_id: model.model_id)
    envelope = JSON.parse(File.read(File.join(__dir__, '../runtime-plan.json')))
    magic, version, length, id, digest = plan.bytes.unpack('a4VVH64H64')
    raise 'Invalid runtime header' unless [magic, version] == envelope.values_at('magic', 'version')
    header = envelope.fetch('header_bytes')
    raise 'Wrong plan identity' unless id == model.model_id && length == plan.bytes.bytesize - header
    raise 'Wrong plan digest' unless digest == Digest::SHA256.hexdigest(plan.bytes[0, 44] + plan.bytes[header..])

    next unless debug

    sources = JSON.parse(File.read(File.join(File.dirname(model.path), CIRCT::Model::SOURCE_FILE)))
    check(schema('source-map'), sources, [sources.merge('version' => 0), sources.merge('signals' => [])])
    raise 'Unrelated source map' unless sources.fetch('fingerprint') == Digest::SHA256.hexdigest(design.bytecode)
    raise 'Invalid signal references' unless sources.fetch('signals').values.flatten.all? do |id|
      sources.fetch('operations').key?(id)
    end
    raise 'Missing output origin' if model.origins('sum').empty?
  end
end
puts 'Verified counter vectors, model manifests, source maps and versioned Rust plans.'
