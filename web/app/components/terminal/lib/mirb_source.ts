export function buildMirbSessionReplaySource(lines: readonly string[]) {
  // Each command must interpolate in its own Ruby binding, after the
  // preceding commands have run. Protect interpolation in this outer string.
  const encodedLines = lines.map(line =>
    JSON.stringify(line).replace(/#(?=[{@$])/g, '\\#')
  ).join(',');
  return [
    '__rhdl_session_binding__ = binding',
    '__rhdl_session_value__ = nil',
    'begin',
    `  [${encodedLines}].each do |__rhdl_session_line__|`,
    "    __rhdl_session_value__ = eval(__rhdl_session_line__, __rhdl_session_binding__, '(rhdl-session)', 1)",
    '  end',
    '  puts "__RHDL_SESSION_RESULT__:" + __rhdl_session_value__.inspect',
    'rescue => __rhdl_session_error__',
    '  puts "__RHDL_SESSION_ERROR__:" + __rhdl_session_error__.message + " (" + __rhdl_session_error__.class.to_s + ")"',
    'end'
  ].join('\n');
}

export function buildMirbCommand(source: string, token: string): Uint8Array {
  // mirb only accepts 1,022 bytes per console line. Send a short command
  // followed by the Ruby source as data, preserving literals and newlines.
  const encoder = new TextEncoder();
  const body = encoder.encode(source);
  const header = encoder.encode([
    'begin',
    `__rhdl_result__ = eval(STDIN.read(${body.byteLength}), binding, '(rhdl)', 1)`,
    "puts '=> ' + __rhdl_result__.inspect",
    `puts '${token}'`,
    'STDOUT.flush',
    'STDERR.flush',
    'rescue => __rhdl_error__',
    "puts '__RHDL_MIRB_ERROR__:' + __rhdl_error__.message + ' (' + __rhdl_error__.class.to_s + ')'",
    `puts '${token}'`,
    'STDOUT.flush',
    'STDERR.flush',
    'end'
  ].join('; ') + '\n');
  const bytes = new Uint8Array(header.byteLength + body.byteLength);
  bytes.set(header);
  bytes.set(body, header.byteLength);
  return bytes;
}
