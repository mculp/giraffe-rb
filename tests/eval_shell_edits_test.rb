# frozen_string_literal: true

require "minitest/autorun"
require "json"
require_relative "../lib/giraffe/eval/shell_edit_detector"
require_relative "../lib/giraffe/eval/trace_analyzer"
require_relative "../lib/giraffe/eval/vanilla_transcript"

# Which repository files a shell command writes.
class EvalShellEditPathsTest < Minitest::Test
  # As a Claude session edits a file when it uses no Edit tool: the new text holds quotes, and code that would itself write.
  REPLACES = <<~SH
    python3 - <<'EOF'
    import re
    p = 'lib/giraffe/branch_name.rb'
    s = open(p).read()
    s = s.replace('''      return "it's reserved" if x
    ''', '''      return "File.write('bin/other', x)"
    ''')
    open(p, 'w').write(s)
    EOF
  SH
  PATHLIB = <<~SH
    cd . && python3 - <<'PY'
    from pathlib import Path
    path = Path("tests/branch_prefix_test.rb")
    text = path.read_text()
    assert "lib/giraffe/x.rb" in text
    path.write_text(text.replace("a", "b"))
    PY
  SH
  PYTHON = {"with open('lib/a.rb', 'a') as f: f.write('x')" => ["lib/a.rb"],
     "f = open('scripts/a.rb', 'r+'); f.write('x')" => ["scripts/a.rb"],
     "open('lib/a.rb', encoding='utf-8', mode='w').write('x')" => ["lib/a.rb"],
     "from pathlib import Path; Path('lib/a.rb').write_bytes(b'x')" => ["lib/a.rb"],
     "import os; open(os.path.join(root, 'lib/a.rb'), 'w').write('x')" => ["lib/a.rb"],
     "open(root + '/lib/a.rb', 'w').write('x')" => ["lib/a.rb"],
     "(root / 'lib/a.rb').write_text('x')" => ["lib/a.rb"],
     "import shutil; shutil.copy('/tmp/a.rb', 'lib/a.rb')" => ["lib/a.rb"],
     "for p in ['lib/a.rb', 'tests/a_test.rb']: open(p, 'w').write('x')" => ["lib/a.rb", "tests/a_test.rb"]}.freeze
  SCRIPTS = {%q(ruby -e 'File.write("lib/a.rb", File.read("lib/a.rb").sub("x", "y"))') => ["lib/a.rb"],
     %q(ruby -Ilib -e 'path = "tests/a_test.rb"; File.open(path, "w") { |f| f.puts 1 }') => ["tests/a_test.rb"],
     "ruby - <<'RB'\n  %w[lib/a.rb lib/b.rb].each do |f|\n    IO.write(f, 'x')\n  end\nRB\n" => ["lib/a.rb", "lib/b.rb"],
     "ruby <<'RB'\nFile.write('tests/a_test.rb', <<~TEST)\n  File.write('lib/fake.rb', '')\nTEST\nRB\n" => ["tests/a_test.rb"],
     %q(node -e 'const fs = require("fs"); fs.writeFileSync("bin/tool", "x")') => ["bin/tool"]}.freeze
  SHELL = {"cat > lib/a.rb <<'EOF'\nclass A; end\nEOF" => ["lib/a.rb"], "cat <<'EOF' >> \"tests/a_test.rb\"\nit's\nEOF\n" => ["tests/a_test.rb"],
     "cp /tmp/a.rb lib/a.rb" => ["lib/a.rb"], "mv lib/a.rb lib/b.rb" => ["lib/a.rb", "lib/b.rb"], "echo x | tee -a scripts/a.rb" => ["scripts/a.rb"],
     "sed -i '' 's/a/b/' lib/a.rb" => ["lib/a.rb"], "for f in tests/a_test.rb; do sed -i 's/a/b/' $f; done" => ["tests/a_test.rb"],
     "grep -rl x lib | xargs sed -i 's/a/b/'" => ["lib/unknown"], "git apply /tmp/fix.patch" => ["lib/unknown"],
     "git apply <<'EOF'\n--- a/tests/a_test.rb\n+++ b/tests/a_test.rb\nEOF" => ["tests/a_test.rb"], "bash -lc 'echo x > lib/a.rb'" => ["lib/a.rb"],
     "echo x > $(pwd)/lib/a.rb" => ["lib/a.rb"],
     "git apply <<'EOF'\n--- a/lib/old.rb\n+++ /dev/null\n--- a/tests/a_test.rb\n+++ b/tests/a_test.rb\nEOF" => ["lib/old.rb", "tests/a_test.rb"]}.freeze
  READS = ["python3 -c 'print(open(\"lib/a.rb\").read())'", "python3 -c \"import json; print(json.load(open('evals/evals.json')), 'lib/a.rb')\"",
     "python3 - <<'EOF'\nimport re\nfor p in ['lib/a.rb']:\n    print(re.findall('x', open(p, 'r', encoding='utf-8').read()))\nEOF",
     "python3 - <<'EOF'\ns = open('lib/a.rb').read()\nopen('/tmp/copy.rb', 'w').write(s)\nEOF", "ruby -e 'puts File.read(\"lib/a.rb\")'",
     "ruby -e 'File.write(\"/tmp/out.txt\", File.read(\"lib/a.rb\"))'", "node -e 'console.log(require(\"fs\").readFileSync(\"lib/a.rb\", \"utf8\"))'",
     "cp lib/a.rb /tmp/a.rb", "grep -rn 'File.write' lib/a.rb", "rg \"open\\(.*'w'\\)\" lib/ | head", "sed -n '1,20p' lib/a.rb",
     "git apply --check /tmp/fix.patch", "cat lib/a.rb > /tmp/a.rb 2>&1", "ruby -Ilib -Itests tests/a_test.rb 2>&1 | tee /tmp/out.log",
     "ruby -Ilib tests/a_test.rb # don't > lib/a.rb"].freeze

  def test_python_heredocs_that_rewrite_repository_files
    assert_writes(REPLACES => ["lib/giraffe/branch_name.rb"], PATHLIB => ["tests/branch_prefix_test.rb"])
  end

  def test_python_writes_in_every_form = assert_writes(PYTHON.transform_keys { |code| "python3 -c \"#{code}\"" })
  def test_ruby_and_node_scripts = assert_writes(SCRIPTS)
  def test_shell_writes = assert_writes(SHELL)
  def test_reading_and_searching_edit_nothing = assert_writes(READS.to_h { |command| [command, []] })

  def test_files_are_named_from_where_a_cd_leads
    assert_writes("cd lib/giraffe && python3 - <<'EOF'\np = 'a.rb'\ns = open(p).read()\nopen(p, 'w').write(s.replace('x', 'y'))\nEOF" => ["lib/giraffe/a.rb"],
                  "cd lib/giraffe; sed -i '' 's/a/b/' a.rb && cd ../../tests && echo x > a_test.rb" => ["lib/giraffe/a.rb", "tests/a_test.rb"],
                  "cd \"$(git rev-parse --show-toplevel)\" && echo x > lib/a.rb" => ["lib/a.rb"], "cd lib 2>/dev/null && echo x > a.rb" => ["lib/a.rb"],
                  "cd lib && cd - && echo x > tests/a_test.rb" => ["tests/a_test.rb"])
  end

  def test_a_cd_out_of_the_repository_or_in_a_subshell
    assert_writes("cd /tmp/scratch && echo x > lib/a.rb" => [], "cd lib && echo x > /tmp/a.rb" => [], "cd $(mktemp -d) && echo x > lib/a.rb" => [],
                  "(cd lib && echo x > a.rb); echo x > tests/a_test.rb" => ["lib/a.rb", "tests/a_test.rb"],
                  "(cd $(mktemp -d) && echo x > lib/a.rb) && echo x > lib/b.rb" => ["lib/b.rb"],
                  "(cd lib && ls ')') > /tmp/log 2>&1; echo x > tests/a_test.rb" => ["tests/a_test.rb"],
                  "(cd lib && (cd /tmp; ls) | tail; echo x > a.rb) 2>&1 | tail -3 && echo x > bin/b" => ["lib/a.rb", "bin/b"])
  end

  def test_a_case_inside_a_subshell_does_not_end_it
    assert_writes("(cd lib; case \"$1\" in\na)\n  (cd /tmp; ls)\n  echo x > a.rb;;\n*) echo x > b.rb;;\nesac); echo x > bin/c" => ["lib/a.rb", "lib/b.rb", "bin/c"])
  end

  def test_an_unknown_directory_after_leaving_the_checkout_is_scratch
    assert_writes("cd /tmp && python3 -c \"open(f'{scratch}/lib/a.rb', 'w').write('x')\"" => [], "cd /tmp && echo x > $SCRATCH/lib/a.rb" => [],
                  "cd /tmp && python3 -c \"open('$PWD/lib/a.rb', 'w').write('x')\"" => ["lib/a.rb"])
  end

  def test_a_name_that_says_it_is_the_checkout_holds_from_anywhere
    assert_writes("cd /tmp && echo x > $OLDPWD/lib/a.rb" => ["lib/a.rb"], "ROOT=$(pwd); cd /tmp && echo x > \"${ROOT}/tests/a_test.rb\"" => ["tests/a_test.rb"],
                  "cd /tmp && python3 -c \"open(f'{repo_root}/lib/a.rb', 'w').write('x')\"" => ["lib/a.rb"], "cd /tmp && echo x > $scratch_root/lib/a.rb" => [])
  end

  def test_a_checkout_named_by_the_script_after_a_cd
    assert_writes("cd lib && python3 -c \"open(f'{root}/tests/a_test.rb', 'w').write('x')\"" => ["tests/a_test.rb"],
                  "cd lib && ruby -e 'File.write(\"\#{root}/lib/a.rb\", \"x\")'" => ["lib/a.rb"])
  end

  def test_a_helper_that_is_handed_the_file_still_counts
    assert_writes("python3 <<EOF\ndef sub(path, a, b):\n    s = open(path).read()\n    open(path, 'w').write(s.replace(a, b))\nsub('lib/a.rb', 'x', 'y')\nEOF" => ["lib/a.rb"])
    assert_writes("python3 - lib/a.rb <<'EOF'\nimport sys\nopen(sys.argv[1], 'w').write('x')\nEOF" => ["lib/a.rb"])
  end

  private

  def assert_writes(expected)
    expected.each { |command, paths| assert_equal paths, Giraffe::Eval::ShellEditDetector.paths(command), command }
  end
end

# What a whole trial that edits only through Bash is credited with.
class EvalShellEditTraceTest < Minitest::Test
  REPO = "/work/repo"
  PROBE = "ruby -Ilib -Itests tests/a_test.rb"
  LINT = "env -u OPENROUTER_API_KEY bundle exec ruby /work/changed_style.rb sandi abc1234"

  def test_a_heredoc_edit_is_where_reproduction_ends_and_verification_starts
    rows = [bash(PROBE, fails: true), bash(heredoc("lib/a.rb")), bash(PROBE), bash(LINT)]
    assert_equal [true, true, true], credited(rows)
    assert_equal [["lib/a.rb"]], edits(rows)
  end

  def test_steps_that_were_skipped_are_still_missing
    assert_equal [false, false, false], credited([bash(heredoc("lib/a.rb"))])
    assert_equal [false, true, false], credited([bash(LINT), bash("#{heredoc('lib/a.rb')}\n#{PROBE}")])
  end

  # Writing the failing test first is reproduction, not the start of the fix.
  def test_an_edit_to_tests_alone_does_not_end_reproduction
    rows = [bash(heredoc("tests/a_test.rb")), bash(PROBE, fails: true), bash(heredoc("lib/a.rb")), bash(PROBE)]
    assert_equal [true, true, false], credited(rows)
  end

  def test_the_checkouts_absolute_path_is_the_repository
    assert_equal [["lib/a.rb"]], edits([bash("cd #{REPO} && #{heredoc("#{REPO}/lib/a.rb")}")])
    assert_empty edits([bash(heredoc("/elsewhere/lib/a.rb"))])
    assert_equal [false, true, false], credited([bash(heredoc("#{REPO}/lib/a.rb")), bash("ruby -Ilib #{REPO}/tests/a_test.rb")])
  end

  def test_the_checkout_named_after_leaving_it_is_still_the_repository
    assert_equal [["lib/a.rb"]], edits([bash("cd /tmp && #{heredoc("#{REPO}/lib/a.rb")}")])
    assert_equal [["lib/a.rb"]], edits([bash("cd /tmp && ls; cd #{REPO} && #{heredoc('lib/a.rb')}")])
    assert_equal [["lib/a.rb"]], edits([bash("cd #{REPO}/lib && sed -i '' 's/a/b/' a.rb")])
    assert_equal [["lib/a.rb"]], edits([bash("cd /tmp && sed -i '' 's/a/b/' #{REPO}/lib/a.rb")])
  end

  # A test that could not load prints no summary, and tee succeeds all the same.
  def test_a_piped_test_needs_its_own_summary_to_count
    edit, piped = bash(heredoc("lib/a.rb")), "#{PROBE} 2>&1 | tee /tmp/a.log"
    assert_equal [false, true, true], [bash(piped), bash(piped, says: "1 runs, 2 assertions, 0 failures"), bash("set -o pipefail; #{piped}")].map { |run| credited([edit, run])[1] }
  end

  def test_a_linter_that_never_started_is_not_credited
    entries = [{kind: :edit, paths: ["lib/a.rb"]}, {kind: :check, command: LINT, exit_code: 127}]
    refute Giraffe::Eval::TraceAnalyzer.from_vanilla(entries)[:ran_lint_or_style]
  end

  private

  def heredoc(path) = "python3 - <<'EOF'\np = '#{path}'\ns = open(p).read()\nopen(p, 'w').write(s.replace(\"it's\", 'x'))\nEOF"

  def bash(command, fails: false, says: "")
    [{"type" => "assistant", "message" => {"content" => [{"type" => "tool_use", "id" => command, "name" => "Bash", "input" => {"command" => command}}]}},
     {"type" => "user", "message" => {"content" => [{"type" => "tool_result", "tool_use_id" => command, "is_error" => fails, "content" => says}]}}]
  end

  def trace(rows)
    spec = Giraffe::Eval::VanillaTranscript::Spec.new(runner: "claude", model: "claude-sonnet-5-6", allowance: 2.0, repo_dir: REPO)
    Giraffe::Eval::VanillaTranscript.new(rows.flatten.map { |row| JSON.generate(row) }, spec: spec).trace
  end

  def edits(rows) = trace(rows).select { |event| event[:kind] == :edit }.map { |event| event[:paths] }

  def credited(rows)
    Giraffe::Eval::TraceAnalyzer.from_vanilla(trace(rows)).values_at(:reproduced_before_fix, :ran_tests_after_final_edit, :ran_lint_or_style)
  end
end
