# Checks in the order it shows (#539), for Previous and Next on an item's page
# and for where approving from Edit goes. Checks lists a page of rows at a
# time, oldest first, then groups each page by what to do (#470), so an
# item's neighbours are found the same way. Only the pages needed are grouped.
class CheckOrder
  attr_reader :rows

  # rows: DataQuality::Review.check_subjects, [type, id, claim id] each.
  # start: the after and pending_after of the Checks page an item was opened from.
  # held: the page being worked through (page_of), so deciding on a row doesn't
  # pull the next page's first one in, behind the place already reached.
  # keep: which rows this item page can open (the others are stepped over).
  # group: the rows of one page in, the same rows as shown out.
  def initialize(rows, start: {}, held: nil, keep: ->(_row) { true }, &group)
    @rows, @keep, @group = rows, keep, group
    from, @held_to = held.to_s.match(/\A(\d*)-(\d*)\z/)&.captures
    offset = from ? claims_through(from) : offset_of(start)
    @pages = slices(rows.first(offset))
    rest = rows.drop(offset)
    if @held_to.present?
      page = rest.take_while { |row| row[2] && row[2] <= @held_to.to_i }
      @held, @held_page = held, @pages.size if page.any?
      @pages << page if page.any?
      rest = rest.drop(page.size)
    end
    @pages += slices(rest)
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

  # The page a row is on, as "claims after this id-up to this id", to hold on
  # to while working through it; nil when there's only one page.
  def page_of(row)
    page = @pages.index { |rows| rows.include?(row) }
    return @held if page == @held_page
    return if @pages.size == 1

    "#{end_of(page - 1) if page.positive?}-#{end_of(page) if page < @pages.size - 1}"
  end

  private
    def slices(rows) = rows.each_slice(Admin::ChecksController::PAGE).to_a

    def locate(row)
      page = @pages.index { |rows| rows.include?(row) }
      [ page, page && shown(page).index(row) ]
    end

    # A page with nothing to open isn't grouped at all.
    def shown(page) = @shown[page] ||= @pages[page].any?(&@keep) ? @group.call(@pages[page]).select(&@keep) : []

    # The last claim id through a page (facts with no claim come after every claim).
    def end_of(page) = page == @held_page ? @held_to : @rows.first(@pages.first(page + 1).sum(&:size)).filter_map { |row| row[2] }.last

    def claims_through(id) = @rows.count { |row| row[2] && row[2] <= id.to_i }

    # How many rows come before the Checks page that start names. The row it
    # names may have been decided since, so its place is found, not the row.
    def offset_of(start)
      return claims_through(start["after"]) unless start["after"] == "done"

      kinds = DataQuality::Review.fact_kinds.map(&:camelize)
      kind, id = start["pending_after"].to_s.split(":", 2)
      last = [ kinds.index(kind.to_s.camelize) || -1, id.to_i ]
      @rows.count { |row| row[2] || ([ kinds.index(row[0]), row[1] ] <=> last) <= 0 }
    end
end
