# What a crawl's stats say about its reads, however the plug-in reports them:
# "index" => "error", "pages" => { "error" => 2 }, "error" => 2 or "lists error" => 2.
#
#   DataQuality::CrawlOutcome.of(stats) # => :read, :failed, :skipped or nil (it reports no reads)
#
# :failed when no read worked and at least one didn't. An index only points at
# the pages or file that hold the data, so when any of those was tried, the
# index's own answer doesn't count (EIA's workbook, the NRC's yearly pages).
module DataQuality::CrawlOutcome
  READ = Today::READ
  FAILED = Today::FAILED_READS.keys.freeze
  # "filings new": read for the first time (SEC).
  WORDS = [ *READ, *FAILED, Today::SKIPPED ].index_by(&:itself).merge("new" => "changed").freeze

  def self.of(stats)
    index, content = stats.to_h.partition { |key, _| key == "index" }.map { |pairs| pairs.flat_map { |key, value| words(key, value) } }
    [ content, index ].map { |found| judge(found) }.then { |judged| judged.find { |each| each.in?(%i[read failed]) } || judged.compact.first }
  end

  # The first failed read's outcome, for the reason shown.
  def self.failure(stats) = stats.to_h.flat_map { |key, value| words(key, value) }.find { |word| FAILED.include?(word) }

  def self.judge(found)
    if found.intersect?(READ) then :read
    elsif found.intersect?(FAILED) then :failed
    elsif found.any? then :skipped
    end
  end

  def self.words(key, value)
    case value
    when Hash then value.select { |_, count| count.to_i.positive? }.keys.filter_map { |word| WORDS[word] }
    when Integer then value.positive? ? [ WORDS[key.split.last] ].compact : []
    else [ WORDS[value] ].compact
    end
  end
  private_class_method :judge, :words
end
