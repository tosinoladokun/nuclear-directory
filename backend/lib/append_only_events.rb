# Makes verification_events append-only in Postgres (#99): a trigger refuses UPDATE and DELETE, so what skips the
# model's callbacks (update_all, delete_all, raw SQL) is refused too. Adding events is untouched. TRUNCATE is allowed:
# only a person clearing a database runs it.
#
# VerificationEvent.correct_history is the one way past it, for that block only.
#
# schema.rb doesn't keep triggers, so a database loaded from it gets this one from lib/tasks/append_only_events.rake,
# and test databases from test_helper.rb.
module AppendOnlyEvents
  TABLE = "verification_events".freeze
  TRIGGER = "verification_events_append_only".freeze
  SETTING = "nuclear_directory.correct_history".freeze

  module_function

  # Does nothing where the trigger is already there, so a rerun takes no lock.
  def install!(connection: ActiveRecord::Base.connection)
    return if installed?(connection:)

    connection.execute(<<~SQL)
      CREATE OR REPLACE FUNCTION #{TRIGGER}() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF current_setting('#{SETTING}', true) = 'on' THEN
          IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
          RETURN NEW;
        END IF;
        RAISE EXCEPTION 'verification_events is append-only: % refused', TG_OP;
      END
      $$;
      CREATE TRIGGER #{TRIGGER} BEFORE UPDATE OR DELETE ON #{TABLE}
        FOR EACH ROW EXECUTE FUNCTION #{TRIGGER}();
    SQL
  end

  def remove!(connection: ActiveRecord::Base.connection)
    connection.execute("DROP TRIGGER IF EXISTS #{TRIGGER} ON #{TABLE}; DROP FUNCTION IF EXISTS #{TRIGGER}()")
  end

  def installed?(connection: ActiveRecord::Base.connection)
    connection.select_value("SELECT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = '#{TRIGGER}' AND tgrelid = to_regclass('#{TABLE}'))")
  end
end
