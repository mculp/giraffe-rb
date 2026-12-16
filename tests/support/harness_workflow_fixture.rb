# frozen_string_literal: true

module HarnessWorkflowFixture
  include HarnessConstants
  include HarnessDoubles

  private def investigate_scope(run, data:, directive:)
    runner, question = workflow_read_runner(data: data, run: run)
    assert_equal "investigate", question["role"]
    yield run, question if block_given?
    workflow_answer_question(run: run, question: question, directive: directive, runner: runner)
  end

  private def workflow_read_runner(data:, run:)
    data["investigate"].unshift("questions" => ["Which scope should this run use?"])
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    question = run.state.fetch("questions").first
    [runner, question]
  end

  private def workflow_answer_question(run:, question:, directive:, runner:)
    run.answer(question.fetch("id"), text: directive)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    [resumed, question]
  end

  private def repair_runner(edit: true)
    data = workflow_copy_fixture
    workflow_prepare_fixture(data: data, edit: edit)
  end

  private def workflow_copy_fixture
    data = script
    first = copy(data["audit"].first)
    first["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "Adjust greeting"}
    data["audit"].unshift(first)
    data
  end

  private def workflow_prepare_fixture(data:, edit:)
    data["build"] << {"output" => {"questions" => [], "summary" => edit ? "Changed greeting" : "No edit"},
                      "writes" => edit ? {"app.rb" => "puts 'fixed again'\n"} : {}}
    data["review"] *= 2
    Giraffe::Runners::Scripted.new(data)
  end

  private def answer_reopened_gate(reply)
    run, runner = read_runner_for_answer_reopened_gate
    ["Hello", reply].each do |answer|
      assert_node_id(run: run, runner: runner, answer: answer)
    end
    execute_scenario(run: run, runner: runner)
  end

  private def assert_node_id(run:, runner:, answer:)
    execute(run, data: runner)
    question = run.state["questions"].fetch(0)
    assert_equal "w-question", question["node_id"]
    run.answer(question["id"], text: answer)
  end

  private def read_runner_for_answer_reopened_gate
    gate = workflow_node("question", before: "BUILD", prompt: "Which greeting?")
    run = start(workflow: {"finish" => "VERIFY", "nodes" => [gate]})
    runner = repair_runner(edit: false)
    [run, runner]
  end

  private def execute_scenario(run:, runner:)
    execute(run, data: runner)
    run
  end

  # Puts the class in as a node's step for the block, whatever was there.
  private def with_step(name, step:)
    original = prepare_name(name: name, step: step)
    yield
  ensure
    Giraffe::Steps.module_exec { remove_const(name) }
    Giraffe::Steps.const_set(name, original) if original
  end

  private def prepare_name(name:, step:)
    original = Giraffe::Steps.module_exec { remove_const(name) } if Giraffe::Steps.const_defined?(name, false)
    Giraffe::Steps.const_set(name, step)
    original
  end
end
