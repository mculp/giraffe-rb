#!/usr/bin/env bash
# Builds the giraffe-rb gem and runs giraffe from what it packed, not from this checkout, so a file the library reads
# at run time that the gemspec leaves out fails here rather than for someone who installed the gem.
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# No license is chosen yet, so `gem build` warns about it; only a failure matters here.
gem build giraffe-rb.gemspec --output "$work/giraffe-rb.gem" >/dev/null 2>"$work/build.err" || { cat "$work/build.err" >&2; exit 1; }
gem unpack "$work/giraffe-rb.gem" --target "$work" >/dev/null
packed="$work/giraffe-rb"

help="$(ruby "$packed/bin/giraffe" --help)" || { echo "giraffe --help failed from the gem" >&2; exit 1; }
grep -q "Usage: giraffe start" <<<"$help" || { echo "giraffe --help failed from the gem" >&2; exit 1; }
echo "ok 1: the packed bin/giraffe runs"

# Every expected role prompt and schema, every contract, and `require "giraffe/rb"` by the name Bundler uses for giraffe-rb.
ruby -I "$packed/lib" -e '
  require "giraffe/rb"
  expected = %w[audit bot_feedback build custom investigate plan pr_body reproduce review spec_audit triage]
  schemas = Dir[File.join(Giraffe::Model::ROOT, "schemas", "*.json")].map { |path| File.basename(path, ".json") }.sort
  prompts = Dir[File.join(Giraffe::Model::ROOT, "prompts", "*.md")].map { |path| File.basename(path, ".md") }.sort
  abort "expected schema roles #{expected.inspect}, got #{schemas.inspect}" unless schemas == expected
  abort "expected prompt roles #{expected.inspect}, got #{prompts.inspect}" unless prompts == expected
  expected.each do |role|
    request = Giraffe::Model::Request.new(role: role, attempt: 1, unit: nil, inputs: {}, cwd: ".", writable: false)
    request.schema
    abort "#{role} has no instructions" if request.instructions.strip.empty?
  end
  shapes = PrGraph::Shapes.build
  abort "no contract shapes built" if shapes.empty?
  abort "loaded models from the checkout, not the gem" unless File.realpath(Giraffe::Model::ROOT) == File.realpath(ARGV.first)
  abort "loaded contracts from the checkout, not the gem" unless File.realpath(PrGraph::Shapes::ROOT) == File.realpath(ARGV.first)
  puts "ok 2: require \"giraffe/rb\" loads every role (#{expected.size}) and contract from the gem"
' "$packed"
grep -q '^  spec.name = "giraffe-rb"' giraffe-rb.gemspec

ruby -I "$packed/lib" -rgiraffe -e '
  abort "missing controller" unless defined?(Giraffe::Controller)
  abort "missing controls" unless defined?(Giraffe::Control::Review) && defined?(Giraffe::Control::RunCommands)
  abort "cannot observe" unless Giraffe::Observer.new(File.join(ARGV.first, "runs")).read.fetch("runs").empty?
  %w[README.md docs/running.md docs/graph-api.md docs/giraffe-local.json].each do |entry|
    abort "missing #{entry}" unless File.file?(File.join(ARGV.first, entry))
  end
  packed_files = Dir.glob("**/*", File::FNM_DOTMATCH, base: ARGV.first).reject { |path| path == "." || path == ".." || path.end_with?("/.", "/..") }
  forbidden = packed_files.select do |path|
    path == "plugins" || path.start_with?("plugins/") ||
      path.end_with?(".mjs", ".html", ".css", ".png") ||
      %w[docs/orca.md docs/workflows.md].include?(path)
  end
  abort "unexpected plugin assets packed: #{forbidden.inspect}" unless forbidden.empty?
  puts "ok 3: the gem includes the controller, observer and controls, with no plugin assets"
' "$packed"

ruby -I "$packed/lib" -e '
  require "rbconfig"
  require "giraffe/runtime"
  %w[Command Repository ScreenChecks Error].each do |name|
    abort "missing Giraffe::#{name}" unless Giraffe.const_defined?(name, false)
  end
  %w[Controller Harness Workflows Control Observer Git].each do |name|
    abort "runtime import loaded Giraffe::#{name}" if Giraffe.const_defined?(name, false)
  end
  loaded = File.realpath(Giraffe::Repository.instance_method(:call).source_location.first)
  abort "runtime loaded from the checkout, not the gem" unless loaded.start_with?("#{File.realpath(ARGV.first)}/")
  output = Giraffe::Command.new.run!([RbConfig.ruby, "-e", "print :ok"], cwd: ARGV.first)
  abort "runtime command failed: #{output.inspect}" unless output == "ok"
  puts "ok 4: require \"giraffe/runtime\" loads only the runtime from the gem"
' "$packed"

ruby -e '
  require "fileutils"
  probe = ARGV.first
  FileUtils.mkdir_p(File.join(probe, "lib/giraffe"))
  FileUtils.cp("giraffe-rb.gemspec", probe)
  FileUtils.cp("lib/giraffe/version.rb", File.join(probe, "lib/giraffe/version.rb"))
  %w[plugins/giraffe/orca-plugin.json plugins/giraffe/worker.mjs plugins/giraffe/bridge.mjs
     plugins/giraffe/panel/index.html docs/orca-preview.png scripts/orca_preview.mjs].each do |path|
    target = File.join(probe, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, "")
  end
  spec = Gem::Specification.load(File.join(probe, "giraffe-rb.gemspec"))
  leaked = spec.files.select { |path| path.start_with?("plugins/") || path.end_with?(".mjs", ".html", ".css", ".png") }
  abort "gemspec bundled desktop assets: #{leaked.inspect}" unless leaked.empty?
  puts "ok 5: giraffe-rb.gemspec ignores desktop plugin files"
' "$work/probe"
echo "5 gem tests passed"
