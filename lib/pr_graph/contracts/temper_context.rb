# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperContext
      LIBRARY = "+roadmap-projects"
      PROJECT_URL = %r{\Ahttps://linear\.app/[^/]+/project/([a-z0-9-]+?)(?:-\h{12})?/?\z}

      def resolve(context, project_url:)
        raise TemperGrounding::Skip, "turned off with --temper-context none" if context == "none"
        return explicit_context(context) if context

        project_context(project_url)
      end

      private

      def explicit_context(context)
        unless context.match?(TemperCli::CONTEXT_REF)
          raise TemperGrounding::Skip, "#{context} is not a context ref (@owner/slug, +team/slug, or a UUID)"
        end

        context
      end

      def project_context(project_url)
        raise TemperGrounding::Skip, "the ticket has no Linear project" if project_url.to_s.empty?

        slug = project_url[PROJECT_URL, 1] or raise TemperGrounding::Skip, "#{project_url} is not a Linear project URL"
        "#{LIBRARY}/#{slug}"
      end
    end
  end
end
