# The questions an agent can ask a release (#1058), as plain Ruby: each tool
# takes a release and its arguments and returns a hash. McpServer offers them
# over MCP; anything else in the app can call them the same way (#1061).
module ReleaseData::Tools
  CREDIT = "Nuclear Directory, nuclear-directory.org, CC BY 4.0".freeze

  # An answer the caller can act on: an unknown slug, or nothing to search by.
  class Refused < StandardError; end

  def self.all = [ SearchCompanies, GetCompany, ListFacilities, GetFacility, GetSummary ]

  def self.find(name) = all.find { |tool| tool::NAME == name.to_s }

  PAGE = "https://nuclear-directory.org/data".freeze

  # The tool's answer, with which release it comes from and the credit line.
  def self.call(name, arguments = {}, release: ReleaseData.current)
    tool = find(name) or raise Refused, "No tool named #{name}."
    result = tool.new(release).call(**arguments.to_h.symbolize_keys.compact)
    result.merge(release: { version: release.version, released_on: release.released_on, doi: release.doi, url: PAGE }.compact, credit: CREDIT)
  end
end
