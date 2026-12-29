# The read-only Postgres role local Metabase uses on production (#111).
# Tosin creates it from the Render shell with `bin/rails
# metabase:create_readonly_role` (Metabase runbook, private backups repo); the password is typed
# there and kept only in his password manager.
#
# Writes fail twice over: its transactions are read-only by default, and the
# role has no INSERT, UPDATE, DELETE or DDL grants anyway (so turning
# read-only off doesn't help). It reads only the tables on READABLE_TABLES,
# never PRIVATE_TABLES (sign-in data, visitors' correction messages and
# contacts, the deploy's records, and the job, cache and cable tables, whose
# rows can carry those), and it's granted nothing on any other database (e.g.
# the preview's). Safe to rerun: it updates the password and reapplies the
# grants. A migration that creates a public-data table adds it to
# READABLE_TABLES and calls `grant!`, so no console step is needed. A restore from backup (pg_dump --no-owner
# --no-acl) doesn't carry roles or grants, so rerun it after one.
module Metabase
  module ReadonlyRole
    NAME = "metabase_ro"
    # The tables it may read: an allow-list (Data Quality and PM, 18 Oct
    # 2026). No default privileges, so a table added later stays unreadable
    # until it's added here on purpose and granted by its own migration
    # (`grant!`). A test fails while any table is in neither list, so each
    # new table is a decision.
    READABLE_TABLES = %w[
      organizations organization_aliases organization_roles organization_technologies
      facilities facility_aliases facility_relationships relationships deal_terms news_items news_mentions licensing_stages
      roles technologies sources evidence former_slugs verification_events candidates crawl_runs
    ].freeze
    # Views it may read, made for it: a private table's safe part (PM, 20
    # Nov: leads without visitors' searches). A view reads its table with its
    # owner's rights, so the table itself stays private. schema.rb doesn't
    # keep views, so a database loaded from it has none until migrated; only
    # views that exist are granted.
    READABLE_VIEWS = %w[metabase_leads].freeze
    # A sighting from what a visitor searched: a search's own key, or a lead
    # list's row whose label says it came from a search (Leads.md imports).
    SEARCH_SIGHTING = "(s->>'key' LIKE 'search:%' OR lower(coalesce(s->>'label', '')) LIKE '%search%')".freeze
    # Leads some other source named, without the search sightings. A security
    # barrier, so a reader's own conditions (a cast that errors on a hidden
    # name, say) run only after the view's filter, never on a hidden row.
    VIEW_SQL = {
      "metabase_leads" => <<~SQL
        CREATE OR REPLACE VIEW metabase_leads WITH (security_barrier = true) AS
        SELECT l.id, l.name, l.normalized_name, l.kind,
               (SELECT jsonb_agg(s) FROM jsonb_array_elements(l.sources) s WHERE NOT #{SEARCH_SIGHTING}) AS sources,
               l.first_seen_on, l.last_seen_on, l.seen_count, l.status, l.reason, l.record_type, l.record_id, l.note,
               l.decided_by, l.decided_at, l.find_attempts, l.next_find_at, l.candidate_id, l.created_at, l.updated_at
        FROM leads l
        WHERE EXISTS (SELECT 1 FROM jsonb_array_elements(l.sources) s WHERE NOT #{SEARCH_SIGHTING})
      SQL
    }.freeze
    # Never readable through Metabase: sign-in data, visitors' correction
    # messages and contacts, the deploy's own records (their reports and
    # errors), and the admin's Today steps (who marked them). Rails' Solid
    # tables too (PRIVATE_PREFIXES).
    PRIVATE_TABLES = %w[users sessions correction_reports data_deploys data_migrations today_steps search_gaps leads dq_actions social_channels social_posts social_post_images pipeline_health_snapshots data_audits autopilot_alerts index_now_submissions checker_verdicts takeoff_proposals social_approvals dataset_releases dataset_release_files switches home_picks].freeze
    # Rails' own Solid Queue, Cache and Cable tables (job arguments can hold
    # an email address).
    PRIVATE_PREFIXES = %w[solid_].freeze
    # Attributes the role must never have; checked on an existing role, since
    # Render's owner (not a superuser) may not set them, and so can't clear them.
    UNSAFE_ATTRIBUTES = %w[rolsuper rolcreaterole rolcreatedb rolreplication rolbypassrls].freeze

    class Unsafe < StandardError; end

    module_function

    # Creates or updates the role in the current database. owner: the role
    # that creates the app's tables, so future tables are readable too.
    def apply!(password:, name: NAME, connection: ActiveRecord::Base.connection)
      raise ArgumentError, "a password of at least 20 characters" if password.to_s.length < 20

      role = connection.quote_column_name(name)
      database = connection.quote_column_name(connection.current_database)
      owner = connection.quote_column_name(connection.select_value("SELECT current_user"))

      connection.transaction do
        ActiveRecord::Base.logger.silence { account_statements(name:, password:, connection:).each { |sql| connection.execute(sql) } }
        # A rerun starts from nothing, so a right granted by hand in between
        # (INSERT on a table, CREATE on the schema) doesn't survive it.
        connection.execute("REVOKE ALL ON ALL TABLES IN SCHEMA public FROM #{role}")
        connection.execute("REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM #{role}")
        connection.execute("REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM #{role}")
        connection.execute("REVOKE ALL ON SCHEMA public FROM #{role}")
        connection.execute("REVOKE ALL ON DATABASE #{database} FROM #{role}")
        connection.execute("ALTER DEFAULT PRIVILEGES FOR ROLE #{owner} IN SCHEMA public REVOKE ALL ON TABLES FROM #{role}")

        connection.execute("GRANT CONNECT ON DATABASE #{database} TO #{role}")
        connection.execute("GRANT USAGE ON SCHEMA public TO #{role}")
        readable = connection.tables & READABLE_TABLES
        connection.execute("GRANT SELECT ON #{readable.map { |t| connection.quote_table_name(t) }.join(', ')} TO #{role}") if readable.any?
        create_views!(connection:)
        views = connection.views & READABLE_VIEWS
        connection.execute("GRANT SELECT ON #{views.map { |v| connection.quote_table_name(v) }.join(', ')} TO #{role}") if views.any?
      end
    end

    # Creates the role if it's new, then sets its password and limits. It
    # names no privileged attributes at all: a new role starts without them,
    # and an existing one that has any is refused, not reused (Render's
    # owner, not a superuser, couldn't take them away). Only a
    # SCRAM-SHA-256 verifier, computed here, is sent: the password itself
    # never reaches Postgres, so no server log can hold it.
    def account_statements(name:, password:, connection:)
      role = connection.quote_column_name(name)
      existing = connection.select_one("SELECT #{UNSAFE_ATTRIBUTES.join(', ')} FROM pg_roles WHERE rolname = #{connection.quote(name)}")
      unsafe = existing.to_h.select { |_, value| value }.keys
      raise Unsafe, "#{name} already exists with #{unsafe.join(', ')}; drop it as a superuser and run this again" if unsafe.any?
      # A member of another role (the app's owner, say) inherits its rights.
      member_of = connection.select_values("SELECT r.rolname FROM pg_auth_members m JOIN pg_roles r ON r.oid = m.roleid " \
        "JOIN pg_roles u ON u.oid = m.member WHERE u.rolname = #{connection.quote(name)}")
      raise Unsafe, "#{name} is a member of #{member_of.join(', ')}; drop the role and run this again" if member_of.any?

      verifier = connection.raw_connection.encrypt_password(password, name, "scram-sha-256")
      [
        ("CREATE ROLE #{role} LOGIN" unless existing),
        "ALTER ROLE #{role} WITH LOGIN CONNECTION LIMIT 5 PASSWORD #{connection.quote(verifier)}",
        "ALTER ROLE #{role} SET default_transaction_read_only = on",
        "ALTER ROLE #{role} SET statement_timeout = '60s'"
      ].compact
    end

    # Grants SELECT on these tables to the role, if it exists. A migration
    # that creates a public-data table calls this; in tests and CI there's no
    # role, so it does nothing. Only tables on the allow-list. Returns what
    # it granted.
    def grant!(tables, name: NAME, connection: ActiveRecord::Base.connection)
      unknown = tables - READABLE_TABLES - READABLE_VIEWS
      raise ArgumentError, "not on the read-only allow-list: #{unknown.join(', ')}" if unknown.any?
      return [] unless connection.select_value("SELECT 1 FROM pg_roles WHERE rolname = #{connection.quote(name)}")

      role = connection.quote_column_name(name)
      tables.each { |table| connection.execute("GRANT SELECT ON #{connection.quote_table_name(table)} TO #{role}") }
      tables
    end

    # (Re)creates the views, so a database loaded from schema.rb (which
    # doesn't keep views) has them too. Safe to rerun.
    def create_views!(connection: ActiveRecord::Base.connection)
      VIEW_SQL.each_value { |sql| connection.execute(sql) }
    end

    def private_tables(connection)
      connection.tables.select { |table| PRIVATE_TABLES.include?(table) || table.start_with?(*PRIVATE_PREFIXES) }
    end

    # Whether the current user may create roles (Render's database owner
    # should); a clear message beats a Postgres error in the shell.
    def can_create_roles?(connection: ActiveRecord::Base.connection)
      connection.select_value("SELECT rolcreaterole OR rolsuper FROM pg_roles WHERE rolname = current_user")
    end
  end
end
