require "test_helper"

class AppendOnlyEventsTest < ActiveSupport::TestCase
  setup do
    @company = Organization.create!(name: "Append Only Co", slug: "append-only-co", verification_status: "pending")
    @company.verify!(by: "human:tosin")
    @event = @company.verification_events.order(:id).last
  end

  # In its own savepoint, so the refusal doesn't end the test's transaction.
  def assert_refused(&)
    error = assert_raises(ActiveRecord::StatementInvalid) { VerificationEvent.transaction(requires_new: true, &) }
    assert_match "verification_events is append-only", error.message
  end

  test "the database refuses what skips the model's callbacks, and raw SQL" do
    assert_refused { VerificationEvent.update_all(reason: "rewritten") }
    assert_refused { VerificationEvent.where(id: @event.id).delete_all }
    assert_refused { @event.update_columns(reason: "rewritten") }
    assert_refused { @event.delete }
    assert_refused { VerificationEvent.connection.execute("DELETE FROM verification_events WHERE id = #{@event.id}") }

    assert_nil @event.reload.reason
  end

  test "decisions, bulk inserts and merges still add events" do
    kept = Organization.create!(name: "Kept Co", slug: "kept-co", verification_status: "verified", verified_by: "human:tosin")

    assert_difference -> { @company.verification_events.count } do
      VerificationEvent.insert!({ subject_type: "Organization", subject_id: @company.id, to_status: "verified", by: "human:tosin", created_at: Time.current })
    end
    result = Directory::FactWriter.merge_organization(from_id: @company.id, into_id: kept.id, by: "human:tosin", reason: "Same company")
    assert result.ok?, result.errors.inspect
    assert_equal kept.id, @company.verification_events.order(:id).last.context.dig("merged_into", "id")
  end

  test "correct_history lets only its own block through" do
    VerificationEvent.correct_history { @event.update_columns(reason: "corrected") }
    assert_equal "corrected", @event.reload.reason
    assert_refused { @event.update_columns(reason: "rewritten") }
  end

  test "an error inside correct_history undoes its change and closes the way past" do
    assert_raises(RuntimeError) do
      VerificationEvent.correct_history do
        @event.update_columns(reason: "half done")
        raise "stopped"
      end
    end

    assert_nil VerificationEvent.find(@event.id).reason
    assert_refused { VerificationEvent.where(id: @event.id).delete_all }
  end

  test "leaving the block early closes the way past too" do
    leave = lambda { VerificationEvent.correct_history { return @event.update_columns(reason: "corrected") } }
    leave.call
    assert_refused { @event.delete }

    VerificationEvent.correct_history { break }
    assert_refused { @event.delete }

    catch(:done) { VerificationEvent.correct_history { throw :done } }
    assert_refused { @event.delete }
  end

  test "a correction inside another leaves the outer one open until it ends" do
    VerificationEvent.correct_history do
      VerificationEvent.correct_history { @event.update_columns(reason: "inner") }
      @event.update_columns(reason: "outer")
    end

    assert_equal "outer", VerificationEvent.find(@event.id).reason
    assert_refused { @event.delete }
  end

  test "the database's own error comes through, not one from closing the way past" do
    assert_raises(ActiveRecord::NotNullViolation) do
      VerificationEvent.correct_history { @event.update_columns(by: nil) }
    end

    assert_refused { @event.delete }
  end

  test "it can be taken off and put back, and putting it back twice is fine" do
    AppendOnlyEvents.remove!
    assert_not AppendOnlyEvents.installed?
    2.times { AppendOnlyEvents.install! }
    assert AppendOnlyEvents.installed?
  end
end
