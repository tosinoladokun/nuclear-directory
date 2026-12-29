require "test_helper"

# Two servers building the home cards at the same moment: the second waits, then reads the picks the first saved (#1143).
# Real connections, so no test transaction.
class HomePickRaceTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  teardown { HomePick.delete_all }

  test "a second build of the cards waits for the first to save" do
    order = Queue.new
    building = Queue.new
    first = Thread.new do
      HomePick.one_at_a_time do
        building << true
        sleep 0.5
        order << :first
      end
    end
    building.pop
    HomeCategories.cards
    order << :second
    first.join

    assert_equal %i[first second], Array.new(2) { order.pop }
  end
end
