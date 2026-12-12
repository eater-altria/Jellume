# Check the release dependency graph without a GitHub token or a workflow run.
require 'yaml'

def workflow(name)
  path = File.expand_path("../.github/workflows/#{name}.yml", __dir__)
  YAML.safe_load(File.read(path))
end

ci = workflow('ci')
direct = workflow('direct-release')
# YAML 1.1 parsers treat the unquoted key "on" as true.
events = direct.fetch('on') { direct.fetch(true) }
raise 'Unexpected release triggers' unless events.keys.sort == %w[push workflow_dispatch]
raise 'Unexpected push branches' unless events.dig('push', 'branches') == ['main']
raise 'CI must be callable' unless ci.fetch('on') { ci.fetch(true) }.key?('workflow_call')

jobs = direct.fetch('jobs')
gate = jobs.fetch('ci')
raise 'Must run local CI' unless gate['uses'] == './.github/workflows/ci.yml'
raise 'CI cannot inherit credentials' if gate.key?('secrets')
[ci, direct].each do |workflow|
  raise 'Default token must be read-only' unless workflow['permissions'] == { 'contents' => 'read' }
end
raise 'Build must wait for CI' unless jobs.dig('build', 'needs') == 'ci'
raise 'Signing must wait for both jobs' unless jobs.dig('release', 'needs').sort == %w[build ci]
raise 'Missing signing environment' unless jobs.dig('release', 'environment') == 'android-direct'
%w[build release].each do |name|
  job = jobs.fetch(name)
  guard = "github.repository == 'eater-altria/Jellume' && github.ref == 'refs/heads/main'"
  raise "Unexpected #{name} guard" unless job['if'] == guard
  checkout = job.fetch('steps').find { |step| step['uses'].to_s.start_with?('actions/checkout@') }
  raise "Wrong #{name} revision" unless checkout.dig('with', 'ref') == '${{ github.sha }}'
end
