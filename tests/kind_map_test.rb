# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/harness"

# A run is pinned to the shapes it was stored under, so every set of shapes a release pinned has to stay buildable.
class KindMapTest < Minitest::Test
  KindMap = Giraffe::Backends::KindMap
  EVENTS = PrGraph::Shapes::EVENT_LOG
  # Pinned by runs stored before a workflow's own nodes could appear in the logs.
  CORE_STAGES_ONLY = {EVENTS => "#{EVENTS}-25ebb16f0b01ff3e", PrGraph::Shapes::ARTIFACT_LOG => "giraffe-run-artifact-log-82c77eb690c8606b",
                      "giraffe-run-verification" => "giraffe-run-verification-42fdd86ebc3e1dcb"}.freeze

  def test_a_run_pinned_before_added_nodes_keeps_its_shapes
    pinned = KindMap.current(PrGraph::Shapes.build(added_nodes: false))
    assert_equal CORE_STAGES_ONLY, pinned.slice(*CORE_STAGES_ONLY.keys)
    assert_equal({activity: true, extras: true, added_nodes: false}, KindMap.variant(pinned))
  end

  def test_only_shapes_this_release_can_build_are_compatible
    current = KindMap.current
    assert_equal [true, false, false], [current, current.merge(EVENTS => "#{EVENTS}-0000000000000000"), current.except(EVENTS)].map { |pin| KindMap.compatible?(pin) }
  end
end
