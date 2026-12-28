# Every company description says what the company does in nuclear (Tosin's hard rule, 27 Dec; docs/DATA.md). A claim whose
# description doesn't is held for Data Quality: never in Today or on an Enrich page, and refused if approved as it is.
#
# Two checks, made by Verify and kept on the claim (candidates.nuclear_work):
# 1. Words: with the company's own names taken out, the description has a nuclear word. Wide on purpose; it stops a
#    company passing on its name (Nuclearn).
# 2. The checker answers one question about the description alone (Verifiers::Agent#nuclear_work). It catches a nuclear
#    word that isn't nuclear work ("heat exchanger reactor").
# Data Quality can overrule the checker's no, never the words: it recommends the claim with a reason after that answer.
# Whether the quote supports the description is Verify's own check, as before.
module DataQuality::NuclearWork
  # Raised when the words or the question change: every open description is then checked again.
  RULE = 1
  # Inside longer words too (microreactor, radioisotope, thermonuclear).
  WORDS = /nuclear|reactor|uranium|thorium|plutonium|tritium|fusion|fission|radioactiv|radiation|isotope|neutron|gamma|enrichment|haleu|triso|fuel\s+cycle|spent\s+fuel|fuel\s+fabrication|dry[\s-]+cask|decommissioning|criticality/i
  # Short capitals, as whole words, as written ("smr" inside a word isn't one).
  CAPITALS = /(?<![[:alnum:]])(?:PWR|BWR|SMR|NRC|UF6)s?(?![[:alnum:]])/

  NO_WORDS = "The description doesn't say what the company does in nuclear".freeze
  WAITING = "The checker hasn't said yet whether the description states nuclear work".freeze

  class << self
    def applies?(claim) = claim.kind == "organization" && claim.payload.to_h["description"].present?

    # Why a claim is Data Quality's and not Tosin's, or nil. Reads only the claim.
    def held_reason(claim)
      return unless applies?(claim)

      check = claim.nuclear_work.to_h
      return (WAITING unless check["before_rule"]) unless answered?(claim)
      return NO_WORDS unless check["words"]

      "#{NO_WORDS}: #{check['reason']}" unless check["says"] || overruled?(claim)
    end

    def held?(claim) = held_reason(claim).present?

    # Whether the claim's description, as it is now, has been checked under this rule.
    def answered?(claim)
      check = claim.nuclear_work.to_h
      check["rule"] == RULE && check["of"] == digest(claim)
    end

    # Data Quality read the checker's no and recommends the claim all the same, with its reason.
    def overruled?(claim)
      claim.dq_recommendation == "approve" && claim.dq_reason.present? && DataQuality::Recommendations.current?(claim) &&
        claim.dq_at.present? && claim.dq_at > Time.iso8601(claim.nuclear_work.fetch("at"))
    end

    # names: every name the company goes by, each taken out whole (never single words of it).
    def words?(description, names)
      rest = names.compact_blank.sort_by { |name| -name.length }.reduce(description.to_s) do |text, name|
        text.gsub(/(?<![[:alnum:]])#{Regexp.escape(name.squish)}(?![[:alnum:]])/i, " ")
      end
      rest.match?(WORDS) || rest.match?(CAPITALS)
    end

    # What Verify keeps on the claim. says: the checker's answer, nil when the words already failed.
    def result(claim, words:, says: nil, reason: nil)
      { "of" => digest(claim), "rule" => RULE, "words" => words, "says" => says, "reason" => reason, "at" => Time.current.iso8601(6) }.compact
    end

    private
      def digest(claim) = Digest::SHA256.hexdigest(claim.payload.to_h["description"].to_s.squish)
  end
end
