# Native tests belong to scheduled or manual workflows, even with a job guard.
require "yaml"

PR_GROUP = { "group" => "${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}",
             "cancel-in-progress" => "${{ github.event_name == 'pull_request' }}" }
# ci.yml also queues default-branch pushes in one group that never cancels.
CI_GROUP = { "group" => "${{ github.workflow }}-${{ github.event.pull_request.number || (github.event_name == 'push' && github.ref) || github.run_id }}",
             "cancel-in-progress" => "${{ github.event_name == 'pull_request' }}" }
REF_GROUP = { "group" => "${{ github.workflow }}-${{ github.ref }}", "cancel-in-progress" => true }
CRON_GROUP = REF_GROUP.merge("group" => "${{ github.workflow }}-${{ github.ref }}-${{ github.event.schedule }}")

def ubuntu?(label)
  label.is_a?(String) && label.match?(/\Aubuntu-[a-z0-9][a-z0-9._-]*\z/i)
end

def linux_job?(job)
  runner = job["runs-on"]
  return true if ubuntu?(runner)

  # Resolve a single static matrix axis, including include-only matrices.
  match = /\A\$\{\{\s*matrix\.([\w-]+)\s*\}\}\z/.match(runner.to_s)
  matrix = job.dig("strategy", "matrix")
  return false unless match && matrix.is_a?(Hash)

  key = match[1]
  labels = matrix.fetch(key, [])
  includes = matrix.fetch("include", [])
  return false unless labels.is_a?(Array) && includes.is_a?(Array)
  return false if labels.empty? && (includes.empty? || (matrix.keys - %w[include exclude]).any?)

  labels.all? { |label| ubuntu?(label) } && includes.all? do |row|
    row.is_a?(Hash) && (row.key?(key) ? ubuntu?(row[key]) : !labels.empty?)
  end
end

# These groups span all refs and workflows. Keep every waiting job, including
# siblings of the same dispatch, when more than one waits for a slot.
def bounded_job?(job)
  group = job["concurrency"]
  return false unless group.is_a?(Hash) && group["queue"] == "max"

  strategy = job["strategy"] || {}
  return %w[dotfiles-macos-1 dotfiles-macos-2].include?(group["group"]) unless strategy["matrix"]

  limit = strategy["max-parallel"]
  return false unless limit.is_a?(Integer) && limit.between?(1, 2)
  matrix = strategy["matrix"]
  group["group"] == "dotfiles-macos-${{ matrix.slot }}" &&
    matrix.is_a?(Hash) && matrix.keys == ["include"] &&
    matrix.fetch("include").all? { |row| [1, 2].include?(row["slot"]) }
end

errors = []
jobs = 0
Dir[".github/workflows/*.{yaml,yml}"].sort.each do |path|
  workflow = YAML.safe_load(File.read(path), aliases: true)
  # Psych reads the unquoted YAML key "on" as true.
  triggers = workflow.fetch("on") { workflow.fetch(true) }
  events = triggers.is_a?(Hash) ? triggers.keys : Array(triggers)
  schedules = triggers.is_a?(Hash) ? Array(triggers["schedule"]) : []
  native = workflow.fetch("jobs").reject { |_, job| linux_job?(job) }
  if schedules.size > 1
    errors << "#{path}: isolate each cron from cancellation" unless workflow["concurrency"] == CRON_GROUP
  elsif !native.empty?
    errors << "#{path}: cancel superseded runs by ref" unless workflow["concurrency"] == REF_GROUP
  end
  unless native.empty?
    schedules.each do |entry|
      errors << "#{path}: use an odd minute at 09 UTC" unless entry["cron"].match?(/\A[0-5]?[13579] 9 /)
    end
    native.each do |name, job|
      errors << "#{path}/#{name}: queue in one of two macOS slots" unless bounded_job?(job)
    end
  end
  next if (events & %w[pull_request push merge_group]).empty?

  if events.include?("pull_request")
    errors << "#{path}: stale PR runs must cancel" unless [PR_GROUP, CI_GROUP].include?(workflow["concurrency"])
    types = triggers.is_a?(Hash) && (triggers["pull_request"] || {})["types"]
    errors << "#{path}: missing ready_for_review" unless Array(types).include?("ready_for_review")
  end

  workflow.fetch("jobs").each do |name, job|
    jobs += 1
    errors << "#{path}/#{name}: use only Ubuntu runners" unless linux_job?(job)
  end
end
abort errors.join("\n") unless errors.empty?
puts "PR, push and merge group: #{jobs} Ubuntu jobs, 0 macOS jobs"
