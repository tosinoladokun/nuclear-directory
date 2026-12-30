# Filters and pages for Data Quality's read-only lists. A filter that is unknown or can't be read is refused (422)
# with why, never ignored: a mistyped one would otherwise return everyone's rows as if they were the answer.
# Lists are in id order, PAGE at a time; next_after is the id to send as after= for the next page, or null.
module Api::DqReads
  extend ActiveSupport::Concern
  include Api::DqAgent
  PAGE = 200
  MAX_ID = (2**63) - 1

  class BadFilter < StandardError; end

  included do
    rescue_from(BadFilter) { |error| render json: { error: error.message }, status: :unprocessable_content }
  end

  private
    def only_filters!(*allowed)
      unknown = request.query_parameters.keys - allowed.map(&:to_s)
      raise BadFilter, "unknown filter #{unknown.join(', ')}; use #{allowed.join(', ')}" if unknown.any?
    end

    # A filter's text, or nil when it wasn't sent. Sent but blank is refused.
    def text(name)
      return unless params.key?(name)

      value = params[name]
      value.is_a?(String) && value.strip.present? ? value.strip : raise(BadFilter, "#{name} is empty or not plain text")
    end

    def id(name) = text(name)&.then { |value| whole_number(name, value) }

    def ids(name)
      list = text(name)&.split(",", -1)&.map { |value| whole_number(name, value.strip) } or return
      raise BadFilter, "send at most #{PAGE} #{name}" if list.size > PAGE

      list
    end

    def choices(name, allowed)
      list = text(name)&.split(",", -1)&.map(&:strip) or return
      wrong = list - allowed
      raise BadFilter, "#{name} must be among #{allowed.join(', ')}" if wrong.any?

      list
    end

    # A day (its start, UTC) or a time with its zone.
    def time(name)
      value = text(name) or return
      day = Date.iso8601(value[0, 10]) # refuses 30 February, which Time.iso8601 would read as 2 March
      return day.in_time_zone("UTC") if value.match?(/\A\d{4}-\d\d-\d\d\z/)
      raise ArgumentError unless value.match?(/(?:Z|[+-]\d\d:?\d\d)\z/)

      Time.iso8601(value)
    rescue ArgumentError
      raise BadFilter, "#{name} must be a day (2026-12-30) or a time with its zone (2026-12-30T04:00:00Z)"
    end

    def whole_number(name, value)
      number = value.to_i if value.match?(/\A[1-9]\d*\z/)
      number && number <= MAX_ID ? number : raise(BadFilter, "#{name} must be record numbers")
    end

    # [this page's rows, the next page's after or nil]
    def page(scope)
      after = id(:after)
      scope = scope.where(id: (after + 1)..) if after
      rows = scope.reorder(:id).limit(PAGE + 1).to_a
      [ rows.first(PAGE), (rows[PAGE - 1].id if rows.size > PAGE) ]
    end
end
