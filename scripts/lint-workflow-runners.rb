# Bound runner use across all workflows for a single PR, before path filtering.
require "yaml"

NON_PR = "github.event_name != 'pull_request'"
DRAFT_GUARD = "#{NON_PR} || !github.event.pull_request.draft"
PER_CRON = { "group" => "${{ github.workflow }}-${{ github.event.pull_request.number || github.event.schedule || github.ref }}",
             "cancel-in-progress" => "${{ github.event_name == 'pull_request' }}" }
PR_LINUX = "${{ github.event_name == 'pull_request' && 'ubuntu-latest' || 'macos-latest' }}"

def requires?(expression, condition)
  return true if expression == condition
  prefix = "(#{condition}) && "
  prefix = "#{condition} && " unless expression.start_with?(prefix) || condition.include?("||")
  return false unless expression.start_with?(prefix)

  # A top-level OR could bypass the condition. Ignore nested terms and strings.
  tail = expression.delete_prefix(prefix).gsub(/'(?:[^']|'')*'/, "literal")
  tail = tail.gsub(/\([^()]*\)/, "term") while tail.match?(/\([^()]*\)/)
  !tail.empty? && !tail.match?(/\|\||[()]/)
end

errors = []
ready_jobs = []
Dir[".github/workflows/*.{yaml,yml}"].sort.each do |path|
  workflow = YAML.safe_load(File.read(path), aliases: true)
  # Psych reads the unquoted YAML key "on" as true.
  triggers = workflow.fetch("on") { workflow.fetch(true) }
  events = triggers.is_a?(Hash) ? triggers.keys : Array(triggers)
  next unless events.include?("pull_request")

  expected = { "group" => "${{ github.workflow }}-${{ github.event.pull_request.number || github.ref }}",
               "cancel-in-progress" => true }
  # Crons share the default-branch ref. With several crons, one group would
  # let a cron or a push cancel another cron's run (#1022).
  crons = triggers.is_a?(Hash) ? Array(triggers["schedule"]).size : 0
  expected = PER_CRON if crons > 1
  rule = crons > 1 ? "each cron needs its own group; only stale PR runs cancel" : "stale PR runs must cancel"
  errors << "#{path}: #{rule}" unless workflow["concurrency"] == expected
  types = triggers.is_a?(Hash) && (triggers["pull_request"] || {})["types"]
  errors << "#{path}: missing ready_for_review" unless Array(types).include?("ready_for_review")

  workflow.fetch("jobs").each do |name, job|
    expression = job["if"].to_s.strip.sub(/\A\$\{\{(.*)\}\}\z/m, '\1').strip
    next if [NON_PR, "github.event_name == 'workflow_dispatch'"].any? { |c| requires?(expression, c) }

    runner = job["runs-on"]
    next if runner == PR_LINUX
    labels = runner.is_a?(Hash) ? runner["labels"] : runner
    next if Array(labels).any? { |label| label.to_s.match?(/\A(?:ubuntu-|windows-|linux\z)/i) }

    # Unknown runners and reusable workflows must also prove the quota bound.
    id = "#{path}/#{name}"
    errors << "#{id}: missing draft guard" unless requires?(expression, DRAFT_GUARD)
    errors << "#{id}: cannot bound a matrix or delegated runner" if job.dig("strategy", "matrix") || !runner
    ready_jobs << id
  end
end
errors << "ready PR allows #{ready_jobs.size} macOS jobs: #{ready_jobs.join(', ')}" if ready_jobs.size > 1
abort errors.join("\n") unless errors.empty?
puts "PR macOS job upper bounds: draft 0, ready #{ready_jobs.size} (#{ready_jobs.join(', ')})"
