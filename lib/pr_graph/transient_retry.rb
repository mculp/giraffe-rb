# frozen_string_literal: true

module PrGraph
  # Bounded retry for clearly transient network failures. The original
  # exception object is always re-raised, never wrapped.
  class TransientRetry
    GH_PATTERNS = Regexp.union(
      /TLS handshake timeout/i, /Operation timed out/i, /i\/o timeout/i,
      /connection (reset|refused)/i, /unexpected EOF/i, /\bEOF\b/i,
      /Could not resolve host/i, /Temporary failure in name resolution/i,
      /HTTP 50[234]/i, /Bad Gateway/i, /Service Unavailable/i,
      /Gateway Timeout/i, /command timed out after/i
    ).freeze

    GIT_PATTERNS = Regexp.union(
      /Recv failure/i, /Operation timed out/i, /Connection reset by peer/i,
      /ssh: connect to host .*: Connection (refused|timed out)/i,
      /Failed to connect/i, /Could not resolve host/i,
      /Temporary failure in name resolution/i, /returned error: 50[234]/i,
      /RPC failed; HTTP 5\d\d/i, /unexpected disconnect/i,
      /(SSL|TLS|GnuTLS|LibreSSL)\b.*(disconnect|timed? ?out|reset)/i
    ).freeze

    PERMANENT = Regexp.union(
      /HTTP 4(01|03|04|22)\b/i, /returned error: 4(01|03|04|22)\b/i,
      /authentication failed/i, /permission denied/i,
      /non-fast-forward/i, /\[(remote )?rejected\]/i, /updates were rejected/i,
      /remote rejected/i, /fetch first/i, /hook declined/i,
      /JSON::ParserError/, /unexpected token|invalid json/i,
      /automatic merge failed|CONFLICT \(/,
      /couldn't find remote ref/i, /does not appear to be a git repository/i
    ).freeze

    def initialize(attempts: 3, delays: [1, 2], sleeper: Kernel.method(:sleep), matcher: GH_PATTERNS)
      @attempts, @delays, @sleeper, @matcher = attempts, delays, sleeper, matcher
    end

    def run(&block)
      attempt(1, &block)
    end

    def retryable?(error)
      message = error.message.to_s
      !PERMANENT.match?(message) && matcher.match?(message)
    end

    private

    attr_reader :attempts, :delays, :sleeper, :matcher

    def attempt(number, &block)
      block.call
    rescue StandardError => error
      raise unless retryable?(error)
      sleeper.call(delays.fetch(number - 1) { raise }) if number < attempts
      number < attempts ? attempt(number + 1, &block) : raise
    end
  end
end
