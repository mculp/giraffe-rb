# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperRead
      def initialize(cli:, context_resolver: TemperContext.new, renderer: TemperBlock.new, text: TemperText.new)
        @cli = cli
        @context_resolver = context_resolver
        @renderer = renderer
        @text = text
      end

      def read(context:, project_url:, brief:)
        ref = context_resolver.resolve(context, project_url: project_url)
        render_context(ref, brief: brief)
      rescue TemperGrounding::Skip, KeyError => e
        {"skipped" => e.is_a?(TemperGrounding::Skip) ? e.message : "Temper read failed: #{e.message}"}
      end

      private

      attr_reader :cli, :context_resolver, :renderer, :text

      def render_context(ref, brief:)
        resources = build_resources(list_rows(ref))
        block = context_block(ref, resources: resources, brief: brief)
        block.merge("origins" => resources.origins, "block" => renderer.render(block))
      end

      def list_rows(ref)
        query(["resource", "list", "--context", ref, "--all", "--with", "open-meta"]).fetch("rows")
      end

      def build_resources(rows)
        TemperResources.new(rows, text: text)
      end

      def context_block(ref, resources:, brief:)
        block = {"context" => ref, "anchor" => load_anchor(resources.anchor)}.merge(resources.sections(brief))
        omitted = resources.omitted
        block["omitted"] = omitted if omitted.any?
        block
      end

      def load_anchor(anchor)
        return unless anchor

        content = query(["resource", "show", anchor.fetch("id")]).fetch("content", "").to_s
        anchor.merge("register" => text.clip(content))
      end

      def query(args)
        cli.call(*args)
      rescue TemperCli::Failed => e
        raise TemperGrounding::Skip, "Temper read failed: #{e.message}"
      rescue TemperCli::Error => e
        raise TemperGrounding::Skip, e.message
      end
    end
  end
end
