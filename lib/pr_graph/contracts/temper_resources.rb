# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperResources
      CAP = 10
      STOPWORDS = %w[about after also from have into must only that their them then there these they this
                     when where which while will with without would should could].freeze

      def initialize(rows, text:)
        @rows = rows
        @text = text
      end

      def anchor
        row = rows.find { |item| type(item) == "goal" && tags(item).include?("roadmap-project") }
        summary(row) if row
      end

      def sections(brief)
        terms = words(brief)
        selected.transform_values { |matches| rank(matches, terms: terms).first(CAP).map { |row| summary(row) } }
      end

      def omitted
        selected.each_with_object({}) do |(name, matches), omitted|
          omitted[name] = matches.length - CAP if matches.length > CAP
        end
      end

      def origins
        rows.each_with_object({}) { |row, index| index_origins(row, index: index) }
      end

      private

      attr_reader :rows, :text

      def selected
        @selected ||= {"requirements" => requirements, "decisions" => decisions, "questions" => questions, "risks" => risks}
      end

      def requirements
        decision_rows.select { |row| tags(row).include?("requirement") && facet(row, key: "status") == "accepted" }
      end

      def decisions
        decision_rows.reject { |row| tags(row).include?("requirement") || facet(row, key: "status") == "superseded" }
      end

      def decision_rows
        rows.select { |row| type(row) == "decision" }
      end

      def questions
        rows.select { |row| type(row) == "question" && facet(row, key: "status") == "open" }
      end

      def risks
        rows.select { |row| type(row) == "concern" && tags(row).include?("risk") && %w[open accepted].include?(facet(row, key: "status")) }
      end

      # Most brief terms shared with the title first, then the most recently updated.
      def rank(rows, terms:)
        key = ->(row) { [(words(row["title"]) & terms).length, row["updated"].to_s] }
        rows.sort { |a, b| key.call(b) <=> key.call(a) }
      end

      def index_origins(row, index:)
        [row["origin_uri"], row.dig("open_meta", "origin_uri")].each do |uri|
          index[uri] = row.fetch("id") unless uri.to_s.empty?
        end
      end

      def summary(row)
        {"id" => row.fetch("id"), "title" => text.line(row.fetch("title"))}
      end

      def words(text)
        text.to_s.downcase.scan(/[a-z0-9]{4,}/).uniq - STOPWORDS
      end

      def type(row)
        row["doc_type_name"]
      end

      def tags(row)
        Array(row.dig("open_meta", "tags")).map(&:downcase)
      end

      def facet(row, key:)
        row.dig("open_meta", "facet", key)
      end
    end
  end
end
