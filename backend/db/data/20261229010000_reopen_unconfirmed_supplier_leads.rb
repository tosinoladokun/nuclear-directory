# Crawl, 28 Dec 2026: supplier leads the finder closed as "Couldn't confirm" after four tries, though Data Quality's
# check of four found four real nuclear suppliers (Paragon, Nutherm, Burns & McDonnell, Tioga Pipe). Their nuclear
# work was on an inner page, or their site's title wasn't a name. The finder in this release reads those pages and
# names, so each lead is found again, PER_NIGHT a night, with two tries left. The finder still needs a sentence on
# the company's own site stating nuclear work, and Data Quality and Tosin still decide.
#
# Pinned on the lead ids in Data Quality's export of 28 Dec 2026: the leads with a website, and three name-only ones
# (BAM Energy, Fermi America, The Nuclear Company). Left closed: Nuclearis (Tosin said no), MobileNuclear and ThorCon
# (neither is a current US company, #987), and the other name-only ones, which are other companies' names, foreign, or
# not companies. A lead whose status or reason has changed since is left as it is, so a rerun changes nothing.
class ReopenUnconfirmedSupplierLeads < DeployData::Migration
  BY = "human:tosin"
  KEY = "crawl:reopened-2026-12".freeze
  LABEL = "Reopened: the check now reads inner pages".freeze
  PER_NIGHT = 20 # of the 30 leads a night, so new ones still get a place
  TRIES_USED = LeadFinding::TRIES - 2
  # How the finder's own closing ends; a person's reason doesn't, whatever it starts with.
  GAVE_UP = /\A#{LeadFinding::UNCONFIRMED}.*\(tried \d+ times over a month\)\z/m
  LEAD_IDS = [ 96, 103, 111, 117, 118, 120, 122, 129, 130, 131, 132, 134, 136, 137, 138, 139, 141, 142, 143, 144, 146, 147, 149, 150, 151,
    152, 153, 154, 155, 157, 158, 160, 161, 163, 165, 168, 172, 173, 175, 178, 180, 181, 182, 183, 184, 186, 187, 188, 190, 192, 193, 194,
    195, 196, 197, 198, 203, 204, 205, 206, 208, 209, 210, 211, 215, 233 ].freeze

  def up
    leads = Lead.where(id: LEAD_IDS).order(:id).select { |lead| reopen?(lead) }
    leads.each_with_index { |lead, position| reopen(lead, AFTER_DEPLOY_WAIT.from_now + (position / PER_NIGHT).days) }
    say "Reopened #{leads.size} of #{LEAD_IDS.size} leads, #{PER_NIGHT} a night: #{leads.map(&:name).join(', ').presence || 'none'}"
  end

  private
    def reopen?(lead)
      return true if lead.kind == "company" && lead.status_ignored? && lead.reason.to_s.match?(GAVE_UP) && !lead.decided_by.to_s.start_with?("human:") && lead.sources.none? { |source| source["key"] == KEY }

      say "Lead #{lead.id} (#{lead.name}) is #{lead.status} now, decided by #{lead.decided_by || 'no one'}; left as it is"
      false
    end

    def reopen(lead, at)
      today = Date.current.to_s
      entry = { "key" => KEY, "label" => LABEL, "times" => 1, "first" => today, "last" => today }
      lead.update!(sources: lead.sources + [ entry ], status: "researching", reason: nil, note: nil, find_attempts: TRIES_USED, next_find_at: at,
        decided_by: nil, decided_at: nil)
    end
end
