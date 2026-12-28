# What kind of source a finding's page is (#1030), worked out from the page's host, never from what a model says.
# The company's own site, an official record (a government register or regulator filing), or anything else: news
# and third-party pages. The Enrich page shows it beside each finding and lists the company's own and the official
# record before the others when they state the same fact.
module SourceType
  COMPANY = :company
  OFFICIAL = :official
  OTHER = :other

  # Government hosts are official records (.gov, .mil, and a country's second-level gov such as gov.uk);
  # the regulator filing sites below are not on one.
  OFFICIAL_HOSTS = %w[sedarplus.ca sedar.com].freeze
  GOVERNMENT = /(?:\A|\.)(?:gov|mil)(?:\.[a-z]{2})?\z/

  LABELS = { COMPANY => "Company site", OFFICIAL => "Official record", OTHER => "News or third party" }.freeze
  RANK = { COMPANY => 0, OFFICIAL => 1, OTHER => 2 }.freeze

  # The type for a page address (or host) and the company's own domain.
  def self.for(url, company_domain)
    host = host_of(url)
    return OTHER if host.blank?
    return COMPANY if company_domain.present? && registrable(host) == registrable(company_domain)
    return OFFICIAL if host.match?(GOVERNMENT) || OFFICIAL_HOSTS.include?(registrable(host))

    OTHER
  end

  def self.label(type) = LABELS.fetch(type)
  def self.rank(type) = RANK.fetch(type)

  # Findings that state the same fact, the company's own and the official record first; the rest keep their order.
  # `fact` says which fact a finding states, `type` its source's type.
  def self.order(items, fact:, type:)
    first = {}
    items.each_with_index { |item, index| first[fact.call(item)] ||= index }
    items.each_with_index.sort_by { |item, index| [ first[fact.call(item)], rank(type.call(item)), index ] }.map(&:first)
  end

  def self.host_of(url)
    text = url.to_s.strip
    host = URI.parse(text.include?("://") ? text : "https://#{text}").host
    host.to_s.downcase.delete_prefix("www.").presence
  rescue URI::InvalidURIError
    nil
  end

  # A host's registrable domain: its last two labels, three under a country's second level (co.uk).
  def self.registrable(host)
    labels = host.to_s.downcase.delete_prefix("www.").split(".")
    keep = labels.size > 2 && labels[-1].length == 2 && %w[co com gov ac org net edu].include?(labels[-2]) ? 3 : 2
    labels.last(keep).join(".")
  end
end
