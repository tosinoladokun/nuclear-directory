# Backend, 28 Dec 2026: before an approved post goes out, the agent opens its source page, and the live server can't open
# the ones these posts have. So they would be stopped on their day, as rows 68 and 84 were. Each gets another page that Data
# Quality read against the post's words. For Exodys that page is ANS's news report, only so the check has a page to open:
# the evidence for its award is still ARPA-E's own page (the "from" address below). Only the source address changes: the
# text, link, hashes, day and status stay as approved, and the source isn't part of what the hashes cover.
#
# Merging this PR is Tosin's approval. A row changes only while it's still the waiting post described here, so a rerun, or
# a post sent or taken out meanwhile, changes nothing. The new pages aren't opened here: a deploy makes no web requests.
class QueuedPostSources < DeployData::Migration
  BY = "human:tosin"
  ARPA_E = "https://arpa-e.energy.gov/programs-and-initiatives/search-all-projects"
  POSTS = [
    { id: 118, slug: "deep-isolation", send_on: "2026-12-29",
      from: "#{ARPA_E}/upwards-universal-performance-criteria-and-canister-advanced-reactor-waste-form-acceptance-borehole-and-mined-repositories-considering-design-safety",
      to: "https://www.deepisolation.com/press/deep-isolation-announces-completion-of-doe-funded-project-advancing-universal-canister-system-for-nuclear-waste-management/" },
    { id: 108, slug: "exodys-energy-inc", send_on: "2026-12-31",
      from: "#{ARPA_E}/integrated-tru-fuel-cycle-analytics-front-end-feedstock-techno-economics-and-deployment-pathways",
      to: "https://www.ans.org/news/2026-10-29/article-8532/does-arpae-selects-eight-transuranic-fuel-development-projects/" },
    { id: 112, slug: "oak-ridge-national-laboratory", send_on: "2027-01-05",
      from: "https://neutrons.ornl.gov/hfir",
      to: "https://neutrons-user-facilities.ornl.gov/facilities/hfir/" }
  ].freeze

  def up
    changed = POSTS.count { |row| change(**row) }
    say "Changed the source of #{changed} of #{POSTS.size} queued posts"
  end

  private
    def change(id:, slug:, send_on:, from:, to:)
      # Locked, so the morning run can't claim it between the check and the change.
      post = SocialPost.lock.find_by(id:)
      skip = if post.nil? then "it's gone"
      elsif post.platform != "x" || post.subject.try(:slug) != slug then "it isn't the X post about #{slug}"
      elsif post.source_url == to then "it already has the new source"
      elsif post.status != "drafted" then "it's #{post.status}, not waiting"
      elsif post.send_on != Date.iso8601(send_on) then "its day is #{post.send_on || 'not set'}, not #{send_on}"
      elsif post.source_url != from then "its source isn't the one expected"
      end
      if skip
        say "Skipped post #{id}: #{skip}"
        return false
      end

      post.update!(source_url: to)
      say "Post #{id} (#{slug}, #{send_on}): source is now #{to}"
      true
    end
end
