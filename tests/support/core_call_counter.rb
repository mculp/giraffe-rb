# frozen_string_literal: true

class CoreCallCounter
  attr_reader :count

  def initialize(receiver, message:)
    @count = 0
    @trace = TracePoint.new(:call, :c_call) do |event|
      record if event.self.equal?(receiver) && event.method_id == message
    end
  end

  def record_calls(&work) = trace.enable(&work)

  private

  attr_reader :trace

  def record = @count = count + 1
end
