# Backend, 27 Dec 2026: four St. Lucie owner links Tosin had just approved came back as "No longer in EIA-860", though
# EIA's stored file still has all four rows (found by Data Quality). Match now looks for the row before it says so; this
# closes the four flags. The approved links aren't touched.
#
# Merging this PR is Tosin's approval. A flag is closed only while it's still open and the file still has its row, so a
# rerun, or one decided meanwhile, changes nothing.
class CloseMistakenNoLongerListed < DeployData::Migration
  BY = "human:tosin"
  FLAGS = [ 13020, 13021, 13022, 13023 ].freeze
  NOTE = "#{DataQuality::Stages::Match::FLAGGED_BY_MISTAKE}: EIA's file still lists this owner"

  def up
    # Each source before its claims, the order a decision locks them in.
    Source.where(id: Candidate.where(id: FLAGS).select(:source_id)).order(:id).lock.load
    flags = Candidate.where(id: FLAGS).order(:id).lock.index_by(&:id)
    closed = FLAGS.count { |id| close(id, flags[id]) }
    say "Closed #{closed} of #{FLAGS.size} mistaken \"no longer listed\" flags"
  end

  private
    def close(id, flag)
      skip = if flag.nil? then "it's gone"
      elsif flag.review_origin != "dropped" || flag.source.source_kind != "eia_owners" then "it isn't an EIA owner's \"no longer listed\" flag"
      elsif !flag.status_needs_review? then "it's already #{flag.status}"
      elsif flag.quote.blank? || !flag.source.content_text.to_s.squish.include?(flag.quote.squish) then "the stored file doesn't have its row"
      end
      if skip
        say "Skipped claim #{id}: #{skip}"
        return false
      end

      flag.update!(status: "rejected", notes: "#{NOTE} (#{reason})", reviewed_by: by, reviewed_at: Time.current)
      say "Closed claim #{id}: #{flag.payload.dig('organization', 'name')}"
      true
    end
end
