require "test_helper"
load Rails.root.join("db/data/20270102040000_clean_burns_mcdonnell_quote.rb")

class CleanBurnsMcdonnellQuoteTest < ActiveSupport::TestCase
  Step = CleanBurnsMcdonnellQuote

  setup do
    @company = Organization.create!(id: Step::COMPANY, name: "Burns & McDonnell", website: "https://burns.example",
      verification_status: "verified", verified_by: "human:tosin", verified_at: Time.utc(2027, 1, 2, 2, 53))
    heading, body = Step::QUOTE.split("? ", 2)
    @page = Source.create!(id: Step::SOURCE, url: "https://burns.example/#lead-finder", source_kind: "lead_finder", crawl_status: "ok",
      content_text: "<html><body><h2>#{ERB::Util.html_escape(heading)}?</h2>\n<p>#{body} Our experience spans decades.</p></body></html>")
    Evidence.create!(id: Step::EVIDENCE, subject: @company, source: @page, quote: Step::WAS, found_by: "crawler", confidence: 0.6, fields: %w[name website])
  end

  def run_it = Step.new(reason: "deploy abc1234, PR #1").tap(&:up).output

  test "the clean quote takes the old one's place, the decision stays, and a rerun changes nothing" do
    decision = @company.reload.slice(:verification_status, :verified_by, :verified_at, :name, :website)
    assert_includes run_it.last, "quote 6789 came off"
    row = Evidence.where(subject: @company).sole
    assert_equal [ Step::QUOTE, @page.id, "crawler", 0.6.to_d, %w[name website] ], [ row.quote, row.source_id, row.found_by, row.confidence, row.fields ]
    assert_equal decision, @company.reload.slice(:verification_status, :verified_by, :verified_at, :name, :website)
    assert_no_difference(-> { Evidence.count }) { assert_equal "Skipped: quote 6789 is already gone", run_it.last }
  end

  test "nothing changes when the quote is another one, the page lacks the clean one, or the company was taken off" do
    @page.update_columns(content_text: "<p>Something else</p>")
    assert_equal "Skipped: the stored page doesn't have the clean quote", run_it.last
    Evidence.find(Step::EVIDENCE).update_columns(quote: "Another")
    assert_equal "Skipped: quote 6789 isn't the one this corrects", run_it.last
    @company.update_columns(verification_status: "unpublished")
    assert_equal "Skipped: Burns & McDonnell is unpublished", run_it.last
    assert_equal [ "Another" ], Evidence.where(subject: @company).pluck(:quote)
  end

  test "a database without the company skips it" do
    Evidence.delete_all
    @company.destroy!
    assert_equal "Skipped: there is no company 470", run_it.last
  end
end
