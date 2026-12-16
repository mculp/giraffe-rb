# frozen_string_literal: true

require_relative "../../../scripts/temper_cli"
require_relative "temper_text"
require_relative "temper_context"
require_relative "temper_resources"
require_relative "temper_block"
require_relative "temper_read"
require_relative "temper_candidate"
require_relative "temper_report"
require_relative "temper_proposal"

module PrGraph
  # Temper stays advisory. Read failures are skipped and the coordinator never invokes this script.
  class TemperGrounding
    class Skip < StandardError; end
    class DraftError < StandardError; end

    Origin = Data.define(:pr, :issue, :team)

    LIBRARY = Contracts::TemperContext::LIBRARY
    CAP = Contracts::TemperResources::CAP
    REGISTER_CHARS = Contracts::TemperText::REGISTER_CHARS
    TITLE_CHARS = Contracts::TemperText::TITLE_CHARS
    FENCE = Contracts::TemperText::FENCE
    PROJECT_URL = Contracts::TemperContext::PROJECT_URL
    KINDS = Contracts::TemperCandidate::KINDS
    STOPWORDS = Contracts::TemperResources::STOPWORDS

    def initialize(cli: TemperCli.new, reader: Contracts::TemperRead.new(cli: cli), proposal_class: Contracts::TemperProposal)
      @reader = reader
      @proposal_class = proposal_class
    end

    def read(context: nil, project_url: nil, brief: "")
      reader.read(context: context, project_url: project_url, brief: brief)
    end

    def propose(read, draft:, origin:)
      build_proposal(read, origin: origin).propose(draft)
    end

    private

    attr_reader :reader, :proposal_class

    def build_proposal(read, origin:)
      proposal_class.new(read, origin: origin)
    end
  end
end
