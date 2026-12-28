require "test_helper"

class DataQuality::SecListingsTest < ActiveSupport::TestCase
  setup do
    @list = Source.create!(url: DataQuality::SecListings::URL, source_kind: "sec_submissions", crawl_status: "ok", fetched_at: Time.current,
      content_text: { fields: %w[cik name ticker exchange],
        data: [ [ 100, "OKLO INC.", "OKLO", "NYSE" ], [ 200, "BERKSHIRE HATHAWAY INC", "BRK-B", "NYSE" ], [ 300, "LUNA INNOVATIONS INC", "LUNA", nil ] ] }.to_json)
  end

  def current?(name, exchange, ticker, cik: nil) = DataQuality::SecListings.current?(Organization.new(name:, sec_cik: cik), exchange:, ticker:)

  test "the ticker, its exchange and the company all have to match" do
    assert current?("Oklo", "NYSE", "OKLO")
    assert current?("Oklo", "NYSE American", "OKLO"), "the list has NYSE American under NYSE"
    assert current?("Berkshire Hathaway", "NYSE", "BRK.B")
    assert_not current?("Oklo", "NASDAQ", "OKLO")
    assert_not current?("Luna Innovations", "NASDAQ", "LUNA"), "listed with no exchange"
    assert_not current?("Other Co", "NYSE", "OKLO"), "the ticker is another company's"
  end

  test "with an SEC number, that decides, not the name" do
    assert current?("Renamed Energy", "NYSE", "OKLO", cik: "0000000100")
    assert_not current?("Oklo", "NYSE", "OKLO", cik: "0000000999")
  end

  test "an old, failed or unreadable list confirms nothing" do
    @list.update!(fetched_at: 8.days.ago)
    assert_not current?("Oklo", "NYSE", "OKLO")
    @list.update!(fetched_at: Time.current, status_reason: "HTTP 500")
    assert_not current?("Oklo", "NYSE", "OKLO")
    @list.update!(status_reason: nil)
    [ "<html>", "null", "[]", "3", "{}", '{"fields":null,"data":null}', '{"fields":["cik","name","ticker","exchange"],"data":[null,[],{},"x"]}',
      '{"fields":["cik","ticker"],"data":[[100,"OKLO"]]}' ].each do |text|
      @list.update!(content_text: text)
      assert_not current?("Oklo", "NYSE", "OKLO"), text
      assert_not current?("Oklo", "NYSE", "OKLO", cik: "0000000100"), text
    end
  end
end
