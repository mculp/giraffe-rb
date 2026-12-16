# frozen_string_literal: true

module PrGraph
  module Programs
    class Cli
      COMMANDS = %w[init plan tick status reopen supervise ask answer questions await watch].freeze

      def self.run(arguments)
        command, id, *args = arguments
        new(id, args: args).dispatch(command)
      rescue ContractError, JSON::ParserError, Errno::ENOENT => error
        warn "ERROR: #{error.message}"
        exit 1
      end

      def dispatch(command)
        abort "Usage: program.rb #{COMMANDS.join('|')} <program-id> ..." unless COMMANDS.include?(command)
        return init if command == "init"
        return ProgramOutput.new(program).run(command) if %w[plan tick status].include?(command)
        return ProgramPolling.new(method(:program), args: args).run(command) if %w[await watch].include?(command)
        ProgramMessages.new(method(:program), id: id, args: args).run(command)
      end

      def initialize(id, args:)
        @id, @args = id, args
      end

      private

      attr_reader :id, :args

      def state_root
        ENV.fetch("PR_GRAPH_STATE_ROOT") { File.join(Dir.home, ".claude", "pr-graph") }
      end

      def directory = File.join(state_root, "programs", id)
      def program = Program.new(dir: directory, runs_dir: File.join(state_root, "runs"))
      def init
        path = args.first || abort("Usage: program.rb init <program-id> <plan.json>")
        plan = JSON.parse(File.read(path))
        abort "plan program_id #{plan['program_id']} does not match #{id}" unless plan["program_id"] == id
        Program.init(directory, plan)
        puts "initialized #{id}"
      end
    end

    class ProgramOutput
      def initialize(program) = @program = program

      def run(command)
        case command
        when "plan" then puts JSON.pretty_generate(program.actions.map { |action| action.except("prompt") })
        when "tick" then puts JSON.generate(program.tick.map { |action| action.except("prompt") })
        when "status" then status
        end
      end

      private

      attr_reader :program

      def status
        rows = [%w[ticket state pr base detail]] + program.status
        widths = rows.transpose.map { |column| column.map(&:length).max }
        rows.each { |row| puts row.each_with_index.map { |cell, index| cell.ljust(widths[index]) }.join("  ").rstrip }
      end
    end

    class ProgramMessages
      COMMANDS = %w[reopen supervise ask answer questions].freeze

      def initialize(factory, id:, args:)
        @factory, @id, @args = factory, id, args
      end

      def run(command)
        method(command).call if COMMANDS.include?(command)
      end

      private

      attr_reader :factory, :id, :args

      def program = factory.call
      def questions = program.open_questions.each { |event| puts Program.describe(event) }

      def reopen
        ticket, reason = args
        abort "Usage: program.rb reopen <program-id> <ticket> <reason>" unless ticket && reason
        puts JSON.generate(program.reopen(ticket, reason: reason).except("prompt"))
      end

      def supervise
        session = args.first || abort("Usage: program.rb supervise <program-id> <session-name>")
        program.supervise(session)
        puts "supervisor of #{id} is #{session}"
      end

      def ask
        ticket, text = args
        abort "Usage: program.rb ask <program-id> <ticket> <question|->" unless ticket && text
        puts JSON.generate(program.ask(ticket, input(text)))
      end

      def answer
        question_id, text = args
        abort "Usage: program.rb answer <program-id> <question-id> <answer|->" unless question_id && text
        program.answer(question_id, input(text))
        puts "answered #{question_id}"
      end

      def input(text) = text == "-" ? $stdin.read : text
    end

    class ProgramPolling
      def initialize(factory, args:)
        @factory, @args = factory, args
      end

      def run(command)
        $stdout.sync = true
        command == "await" ? await : watch
      end

      private

      attr_reader :factory, :args

      def await
        question = args.first || abort("Usage: program.rb await <program-id> <question-id> [--timeout seconds]")
        # Re-arm before the background shell reaches its two-hour cap.
        timeout = args[1] == "--timeout" ? Integer(args[2]) : 100 * 60
        wait_for_answer(question, deadline: Time.now + timeout)
      end

      def wait_for_answer(question, deadline:)
        loop do
          answer = factory.call.answer_for(question)
          return puts(answer["text"]) if answer
          wait_or_time_out(question, deadline: deadline)
        end
      end

      def wait_or_time_out(question, deadline:)
        return sleep(15) if Time.now < deadline
        puts "question #{question} is still open; run await again"
        exit 3
      end

      def watch
        offset = args.first == "--all" ? 0 : factory.call.events_after(0).last
        loop do
          offset = print_events(offset)
          sleep 15
        end
      end

      def print_events(offset)
        found, new_offset = factory.call.events_after(offset)
        found.each { |event| puts Program.describe(event) }
        new_offset
      end
    end
  end
end
