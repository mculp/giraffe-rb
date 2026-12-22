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

ruby "$packed/bin/giraffe" --help | grep -q "Usage: giraffe start" || { echo "giraffe --help failed from the gem" >&2; exit 1; }
echo "ok 1: the packed bin/giraffe runs"

# Every role's prompt and schema, every contract, and `require "giraffe"` by the name Bundler uses for giraffe-rb.
ruby -I "$packed/lib" -e '
  require "giraffe/rb"
  roles = Dir[File.join(Giraffe::Model::ROOT, "schemas", "*.json")].map { |path| File.basename(path, ".json") }
  abort "no roles packed" if roles.empty?
  roles.each do |role|
    request = Giraffe::Model::Request.new(role: role, attempt: 1, unit: nil, inputs: {}, cwd: ".", writable: false)
    request.schema
    abort "#{role} has no instructions" if request.instructions.strip.empty?
  end
  PrGraph::Shapes.build
  abort "loaded from the checkout, not the gem" unless File.realpath(Giraffe::Model::ROOT) == File.realpath(ARGV.first)
  puts "ok 2: require \"giraffe/rb\" loads every role (#{roles.size}) and contract from the gem"
' "$packed"
grep -q '^  spec.name = "giraffe-rb"' giraffe-rb.gemspec

ruby -I "$packed/lib" -rgiraffe -e '
  abort "missing controller" unless defined?(Giraffe::Controller)
  abort "missing controls" unless defined?(Giraffe::Control::Review) && defined?(Giraffe::Control::RunCommands)
  abort "cannot observe" unless Giraffe::Observer.new(File.join(ARGV.first, "runs")).read.fetch("runs").empty?
  plugin = File.join(ARGV.first, "plugins/giraffe")
  manifest = JSON.parse(File.read(File.join(plugin, "orca-plugin.json")))
  entries = [manifest.fetch("main"), manifest.dig("contributes", "panels", 0, "entry"), "bridge.mjs"]
  entries.concat(Dir["plugins/giraffe/panel/*"].map { |path| path.delete_prefix("plugins/giraffe/") })
  entries.each { |entry| abort "missing #{entry}" unless File.file?(File.join(plugin, entry)) }
  %w[docs/orca.md docs/workflows.md docs/giraffe-local.json docs/orca-preview.png docs/orca-launch.png
     docs/orca-studio.png scripts/orca_preview.mjs].each do |entry|
    abort "missing #{entry}" unless File.file?(File.join(ARGV.first, entry))
  end
  puts "ok 3: the gem includes the controller, observer, controls, Orca plugin and guide"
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
"$packed/bin/giraffe-auspecs-selector" --help | grep -q 'Usage: giraffe-auspecs-selector' || { echo "packed selector failed" >&2; exit 1; }
echo "ok 5: the packed selector runs by its executable name"
echo "5 gem tests passed"
