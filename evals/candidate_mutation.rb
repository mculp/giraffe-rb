# frozen_string_literal: true

module CandidateEval
  class Mutation
    DOLLAR_MUTATIONS = {
      "returns-cents" => -> { total_cents.to_s },
      "no-padding" => -> { (total_cents / 100.0).to_s },
      "truncates" => -> { format("%.2f", total_cents / 100) }
    }.freeze

    def initialize(feature, variant:, target: Acme::VendorList)
      @feature, @variant, @target = feature, variant, target
    end

    def apply
      return unless target.method_defined?(feature)
      patch = Module.new
      patch.define_method(feature, &replacement(patch))
      target.prepend(patch)
      puts "PR_GRAPH_EVAL_MUTANT_APPLIED=#{feature}:#{variant}"
    end

    private

    attr_reader :feature, :variant, :target

    def replacement(patch)
      return unfiltered(patch) if variant == "returns-all"
      return empty_result if variant == "returns-none"
      return without_validation if variant == "no-validation"
      DOLLAR_MUTATIONS.fetch(variant) { ->(*) {} }
    end

    # Capture the public constructor input so the mutation preserves input order
    # and works independently of the candidate's instance variable names.
    def unfiltered(patch)
      inputs = ObjectSpace::WeakKeyMap.new
      initialize_method = target.instance_method(:initialize)
      patch.define_method(:initialize, &track_input(initialize_method, inputs: inputs))
      ->(*) { inputs[self] }
    end

    def track_input(initialize_method, inputs:)
      lambda do |vendors, *args, **options, &block|
        initialize_method.bind_call(self, vendors, *args, **options, &block)
        inputs[self] = vendors
      end
    end

    def empty_result
      original = target.instance_method(feature)
      ->(*args) { original.bind_call(self, *args) && [] }
    end

    def without_validation
      original = target.instance_method(feature)
      recover = method(:ignore_invalid_status)
      ->(*args) { recover.call { original.bind_call(self, *args) } }
    end

    def ignore_invalid_status
      yield
    rescue ArgumentError
      []
    end
  end

  class FeatureProbe
    def initialize(feature)
      @feature = feature.to_sym
    end

    def install
      runner = Minitest::Test.instance_method(:run)
      probe = self
      patch = Module.new { define_method(:run) { probe.observe { runner.bind_call(self) } } }
      Minitest::Test.prepend(patch)
    end

    def observe
      exercised = false
      trace = TracePoint.new(:call) { |event| exercised = true if candidate_call?(event) }
      result = trace.enable { yield }
      puts "PR_GRAPH_COMMITTED_FEATURE_TEST=#{feature}" if exercised && result.passed? && result.assertions.positive?
      result
    end

    private

    attr_reader :feature

    def candidate_call?(event)
      event.method_id == feature && event.self.is_a?(Acme::VendorList)
    end
  end
end
