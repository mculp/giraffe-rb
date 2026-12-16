# frozen_string_literal: true

module HarnessScreensFixture
  include HarnessConstants
  include HarnessDoubles

  private def unverifiable_audit(data)
    copy(data["audit"][0]).tap do |audit|
      audit["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unverifiable", "reason" => "Cannot tell from here"}
    end
  end

  private def unmet_audit(data)
    unverifiable_audit(data).tap { |audit| audit["clauses"][0]["verdict"] = "unmet" }
  end

  private def distinct_edits_script(count, audit_rows: nil)
    data = script
    data["build"] += (1..count).map { |n| edit("Attempt #{n}", content: "puts 'fixed v#{n}'\n") }
    data["review"] *= (count + 1)
    data["audit"] = audit_rows || ([unmet_audit(data)] * (count + 1))
    data
  end

  # A screen check that draws the named pictures, the way a browser suite's --shots does.
  private def draws(*names)
    [RbConfig.ruby, "-e", "%w[#{names.join(' ')}].each { |name| File.binwrite(File.join(ARGV[0], name), 'picture of ' + name) }", "{shots}"]
  end

  private def ruled(*rows) = copy(script["audit"][0]).merge("screens" => rows)

  private def looks_fine(name) = {"name" => name, "verdict" => "fits", "note" => "All of it is on the screen"}

  private def looks_broken(name, note:) = {"name" => name, "verdict" => "broken", "note" => note}
end
