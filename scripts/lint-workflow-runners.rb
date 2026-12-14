# Native tests belong to scheduled or manual workflows, even with a job guard.
require "yaml"

PR_GROUP = { "group" => "${{ github.workflow }}-${{ github.event.pull_request.number || github.ref }}",
             "cancel-in-progress" => true }
CRON_GROUP = { "group" => "${{ github.workflow }}-${{ github.event.schedule || github.ref }}",
               "cancel-in-progress" => false }

errors = []
jobs = 0
Dir[".github/workflows/*.{yaml,yml}"].sort.each do |path|
  workflow = YAML.safe_load(File.read(path), aliases: true)
  # Psych reads the unquoted YAML key "on" as true.
  triggers = workflow.fetch("on") { workflow.fetch(true) }
  events = triggers.is_a?(Hash) ? triggers.keys : Array(triggers)
  if triggers.is_a?(Hash) && Array(triggers["schedule"]).size > 1
    errors << "#{path}: isolate each cron from cancellation" unless workflow["concurrency"] == CRON_GROUP
  end
  next if (events & %w[pull_request push merge_group]).empty?

  if events.include?("pull_request")
    errors << "#{path}: stale PR runs must cancel" unless workflow["concurrency"] == PR_GROUP
    types = triggers.is_a?(Hash) && (triggers["pull_request"] || {})["types"]
    errors << "#{path}: missing ready_for_review" unless Array(types).include?("ready_for_review")
  end

  workflow.fetch("jobs").each do |name, job|
    jobs += 1
    # A literal runner cannot be changed by a matrix, input or expression.
    next if %w[ubuntu-latest ubuntu-24.04].include?(job["runs-on"])

    errors << "#{path}/#{name}: use a fixed Ubuntu runner"
  end
end
abort errors.join("\n") unless errors.empty?
puts "PR, push and merge group: #{jobs} Ubuntu jobs, 0 macOS jobs"
