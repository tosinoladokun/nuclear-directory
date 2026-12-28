# co_owns: a company that holds part of a joint venture, pointing from the owner to the venture, e.g. General Atomics
# co_owns ConverDyn. subsidiary_of says one parent has control, which a partnership of two doesn't.
class AddCoOwnsRelationship < ActiveRecord::Migration[8.1]
  BEFORE = %w[supplies invests_in funds offtake_with subsidiary_of].freeze

  def up = allow(BEFORE + %w[co_owns])
  def down = allow(BEFORE)

  private
    def allow(types)
      remove_check_constraint :relationships, name: "relationships_relationship_type_check"
      add_check_constraint :relationships, "relationship_type IN (#{types.map { |type| "'#{type}'" }.join(", ")})", name: "relationships_relationship_type_check"
    end
end
