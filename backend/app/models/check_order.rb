# Checks in the order it shows (#539), for Previous and Next on an item's page
# and for where approving from Edit goes. Checks lists a page of rows at a
# time, oldest first, then groups each page by what to do (#470), so an
# item's neighbours are found the same way. Only the pages needed are grouped.
class CheckOrder
  attr_reader :rows

  # rows: DataQuality::Review.check_subjects, [type, id, claim id] each.
  # start: the after and pending_after of the Checks page an item was opened from.
  # group: the rows of one page in, the same rows as shown out.
  # keep: which rows this item page can open (the others are stepped over).
  def initialize(rows, start: {}, keep: ->(_row) { true }, &group)
    @rows, @keep, @group = rows, keep, group
    offset = offset_of(start)
    @pages = rows.first(offset).each_slice(Admin::ChecksController::PAGE).to_a + rows.drop(offset).each_slice(Admin::ChecksController::PAGE).to_a
    @shown = {}
  end

  # { index:, total:, previous:, next: } of a row, or nil when it isn't listed.
  def position(row)
    page, at = locate(row)
    return unless at

    { index: @pages.first(page).sum { |rows| rows.count(&@keep) } + at + 1, total: @rows.count(&@keep),
      previous: at.positive? ? shown(page)[at - 1] : (page - 1).downto(0).lazy.filter_map { |number| shown(number).last }.first,
      next: following(row).first }
  end

  # The rows after this one, as shown, each page grouped only when it's reached.
  def following(row)
    page, at = locate(row)
    return [].lazy unless at

    rest = shown(page).drop(at + 1)
    (page...@pages.size).lazy.flat_map { |number| number == page ? rest : shown(number) }
  end

  private
    def locate(row)
      page = @pages.index { |rows| rows.include?(row) }
      [ page, page && shown(page).index(row) ]
    end

    def shown(page) = @shown[page] ||= @group.call(@pages[page]).select(&@keep)

    # How many rows come before the Checks page that start names.
    def offset_of(start)
      after = start["after"].to_s
      return @rows.count { |row| row[2] && row[2] <= after.to_i } unless after == "done"

      kind, id = start["pending_after"].to_s.split(":", 2)
      last = @rows.index([ kind.to_s.camelize, id.to_i, nil ])
      last ? last + 1 : @rows.count { |row| row[2] }
    end
end
