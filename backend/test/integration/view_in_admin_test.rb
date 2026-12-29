require "test_helper"
require_relative "../support/directory_builders"

# "View in admin" on a company or plant page (#1024): a signed-in admin sees it, and nobody else ever does, cached page
# or not.
class ViewInAdminTest < ActionDispatch::IntegrationTest
  include DirectoryBuilders

  setup do
    @store, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
    @caching, ActionController::Base.perform_caching = ActionController::Base.perform_caching, true
    DataVersion.expire!
    @company = cite!(company("Link Co"))
    @plant = cite!(plant("Link Station"))
    @pages = { company_path(slug: @company.slug) => admin_record_path(type: "Organization", id: @company.id),
      plant_path(slug: @plant.slug) => admin_record_path(type: "Facility", id: @plant.id) }
    @admin = users(:admin)
  end

  teardown do
    Rails.cache = @store
    ActionController::Base.perform_caching = @caching
    DataVersion.expire!
  end

  def assert_no_link(path, why)
    get path
    assert_response :success
    assert_no_match(/View in admin|nd-adminstrip/, response.body, "#{path}: #{why}")
  end

  test "a signed-in admin gets the link to the record's admin page, on a first build and from the cache" do
    sign_in_as(@admin)
    @pages.each do |path, record|
      2.times do
        get path
        assert_select "a[href=?]", record, text: "View in admin", count: 1
      end
      get record
      assert_response :success
    end
  end

  test "a page an admin built first is served to a visitor without the link" do
    sign_in_as(@admin)
    @pages.each_key { |path| get path }
    sign_out
    @pages.each_key { |path| assert_no_link(path, "a visitor, after an admin's visit filled the cache") }
  end

  test "signed out, an expired session, or only the year-long analytics cookie: no link" do
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[AdminVisitor::INTERNAL_COOKIE] = "1"
    cookies[AdminVisitor::INTERNAL_COOKIE.to_s] = jar[AdminVisitor::INTERNAL_COOKIE]
    @pages.each_key { |path| assert_no_link(path, "the analytics cookie alone") }

    sign_in_as(@admin)
    Current.session.update_columns(created_at: 31.days.ago)
    @pages.each_key { |path| assert_no_link(path, "a session past 30 days") }

    Current.session.destroy!
    @pages.each_key { |path| assert_no_link(path, "a session that was ended, its cookie still sent") }
  end

  test "a visitor's page never looks up a session, and the admin page itself still asks for sign-in" do
    lookups = []
    counter = ->(*, payload) { lookups << payload[:sql] if payload[:sql].match?(/"sessions"/) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { @pages.each_key { |path| get path } }
    assert_empty lookups

    @pages.each_value do |record|
      get record
      assert_redirected_to new_session_path
    end
  end
end
