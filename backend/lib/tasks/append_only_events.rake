# schema.rb keeps no triggers, so a database loaded from it gets this one here, as migrating would have.
%w[db:schema:load db:prepare].each do |name|
  Rake::Task[name].enhance { AppendOnlyEvents.install! } if Rake::Task.task_defined?(name)
end
