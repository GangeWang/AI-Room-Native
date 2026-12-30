# Run from the checkout root with the system Ruby. Exercises the exact
# literals and directory-prefix patterns used by this repository.
require 'yaml'
paths = ARGV.empty? ? %w[.github/workflows/core-linux.yml .github/workflows/macos.yml] : ARGV
failed = 0
def events(workflow)
  entries = YAML.safe_load(File.read(workflow))
  # Psych with YAML 1.1 reads an unquoted "on" as a boolean.
  [entries['on'] || entries.fetch(true), entries.fetch('jobs')]
end
paths.each do |path|
  triggers, jobs = events(path)
  checkout = jobs.values.flat_map { |j| j.fetch('steps', []).map { |s| s['uses'] }.compact }.grep(/^actions\/checkout@/)
  if checkout != ['actions/checkout@v7'] * 5
    puts "FAIL #{File.basename(path)} checkout #{checkout.join(',')}"
    failed += 1
  else
    puts "ok #{File.basename(path)} 5 x checkout v7"
  end
  if triggers['push'] != {'branches' => ['main']} || !triggers.key?('pull_request')
    warn "FAIL #{path} changed events"
    failed += 1
  end
  next if File.basename(path) == 'macos.yml'
  patterns = triggers.fetch('pull_request').fetch('paths')
  cases = {
    'cli/Sources/AIROOMHostKit/Pages/DeskAttachments.swift'=>true,
    'cli/Sources/AIROOMHostKit/HostSession.swift'=>true,
    'cli/Tests/AIROOMHostTests/DeskFileDeliveryTests.swift'=>true,
    'cli/Tests/AIROOMHostTests/Fixtures/sub/example.json'=>true,
    'cli/README.md'=>false, 'README.md'=>false, 'docs/verification/report.md'=>false,
    'cli/Sources/airoom-host/main.swift'=>false, 'windows/AIROOMDesktop/App.xaml'=>false,
    'Package.swift'=>true, 'Package.resolved'=>true, 'core/Tests/a.swift'=>true,
    'macos/Sources/a.swift'=>true, '.github/workflows/core-linux.yml'=>true,
    '.github/scripts/test-tested.sh'=>true, '.github/workflows/windows.yml'=>false
  }
  raise 'unexpected patterns' if patterns.any? { |p| !p.match?(%r{\A[\w./-]+(?:\*\*)?\z}) }
  cases.each do |name, expect|
    seen = patterns.any? { |p| p.end_with?('/**') ? name.start_with?(p[0...-2]) : name == p }
    puts "#{seen == expect ? 'ok' : 'FAIL'} #{name} expected=#{expect} matched=#{seen}"
    failed += 1 if seen != expect
  end
end
exit(failed == 0 ? 0 : 1)
