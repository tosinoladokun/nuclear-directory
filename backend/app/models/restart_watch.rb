# A plant we show as not operating starts making power (#893): today that is only Palisades. Read from
# NRC's daily power status file as the nightly crawl stored it (nrc_power_status), so nothing is fetched here.
#
#   RestartWatch.new(now:).restarted # => "NRC reports Palisades at 12% power on 3 Jan 2027, but …", or nil
#   RestartWatch.new(now:).blind     # => "NRC's power file can't show whether Palisades has restarted: …", or nil
#
# docs/DATA.md (Plant status): a reactor NRC lists is operating once the file shows it above 0% on any of its 365 days.
# So one day above 0% is enough, and it stays a problem until a person changes the unit's status. This never does.
class RestartWatch
  # NRC reports every day; a few days' gap is a late file, more means a restart could be missed.
  STALE_DAYS = 5
  KEY = "plant-restarted".freeze

  def initialize(now: Time.current)
    @now = now
  end

  def restarted
    running = watched.filter_map do |unit|
      if (row = latest_with_power(unit)) then "#{unit.name} at #{row.power}% power on #{day(row.on)}"
      elsif already_said?(unit) then "#{unit.name} at some power on an earlier day"
      end
    end
    "NRC reports #{running.to_sentence}, but we show #{running.one? ? 'it' : 'them'} as not operating. Change the status, with NRC's power file as the source" if running.any?
  end

  # Why a restart would go unseen, or nil: no news must mean no power, not no file.
  def blind
    return if watched.empty?

    newest = rows.map(&:on).max
    # On the newest day: an old line for the plant says nothing about now.
    missing = watched.reject { |unit| rows_for(unit).any? { |row| row.on == newest } }
    why =
      if newest.nil? then "none is stored"
      elsif newest < @now.to_date - STALE_DAYS then "its newest day is #{day(newest)}"
      elsif missing.any? then "its newest day doesn't name #{missing.map(&:name).to_sentence}"
      end
    "NRC's power file can't show whether #{watched.map(&:name).to_sentence} restarted: #{why}" if why
  end

  private
    # Units, as NRC reports power for each reactor, not each site.
    def watched
      @watched ||= Facility.published.not_operating.where(facility_type: "power_reactor").where.not(parent_id: nil).order(:name).to_a
    end

    def rows = @rows ||= DataQuality::Plugins::NrcReactorList::StatusFile.rows(Directory::StatusChange.nrc_status_file&.content_text)
    def rows_for(unit) = rows.select { |row| DataQuality::Plugins::NrcReactorList.same_unit?(unit.name, row.unit) }
    def latest_with_power(unit) = rows_for(unit).select { |row| row.power.positive? }.max_by(&:on)

    # An alert already open for this unit stays until its status is changed: a file that lost those days isn't
    # "back to normal".
    def already_said?(unit)
      @open_alert ||= AutopilotAlert.open.find_by(key: KEY)&.title.to_s
      @open_alert.match?(/(?<![[:alnum:]])#{Regexp.escape(unit.name)} at /)
    end

    def day(date) = date.strftime("%-d %b %Y")
end
