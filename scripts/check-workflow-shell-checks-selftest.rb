#!/usr/bin/env ruby
# frozen_string_literal: true

# Negative and positive controls for check-workflow-shell-checks.rb: shell
# forms it must reject or accept, the workflow-file mapping of its findings,
# its command-line exit statuses, and a reversion of every converted check in
# the repository's workflows.

require "open3"
require "rbconfig"
require "tmpdir"
require_relative "check-workflow-shell-checks"

ROOT = File.expand_path("..", __dir__)
CHECKER = File.join(__dir__, "check-workflow-shell-checks.rb")
FAILURES = []

def expect_scan(name, script, expected)
  actual = WorkflowShellChecks.scan(script)
  FAILURES << "#{name}: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
end

def run_checker(*arguments)
  Open3.capture3(RbConfig.ruby, CHECKER, *arguments)
end

# Each form leaves the status of a check unconsumed; [line, kind] is the finding.
[
  ["[[ ]] before another command", %([[ -n "$x" ]]\necho next\n), [[1, :dbracket]]],
  ["[[ ]] as the last command", %(set -euo pipefail\n[[ -n "$x" ]]\n), [[2, :dbracket]]],
  ["(( ))", "(( count > 0 ))\necho next\n", [[1, :arith]]],
  ["! command", "! grep -q x file\necho next\n", [[1, :bang]]],
  ["! as the last command", "echo a\n! test -e x\n", [[2, :bang]]],
  ["negated [[ ]]", "! [[ -e x ]]\necho\n", [[1, :bang]]],
  ["check that ends an && list", "cd dir && [[ -f x ]]\necho\n", [[1, :dbracket]]],
  ["check that ends an || list", "test -f a || [[ -f b ]]\necho\n", [[1, :dbracket]]],
  ["first of two checks on a line", "[[ a ]]; [[ b ]] || exit 1\n", [[1, :dbracket]]],
  ["check in an if body", "if true; then\n  [[ -f x ]]\nfi\n", [[2, :dbracket]]],
  ["check in an else body", "if true; then :; else [[ -f x ]]; fi\n", [[1, :dbracket]]],
  ["check in an elif body", "if a; then :; elif b; then (( n )); fi\n", [[1, :arith]]],
  ["check in a for body", %(for f in a b; do\n  [[ -f "$f" ]]\ndone\n), [[2, :dbracket]]],
  ["check in a while body", %(while read -r line; do ! test -n "$line"; done <input\n), [[1, :bang]]],
  ["check in a group", "{ [[ -f x ]]; }\n", [[1, :dbracket]]],
  ["check that ends a consumed group", "{ echo; [[ -f x ]]; } || exit 1\n", [[1, :dbracket]]],
  ["check in a subshell", "( [[ -f x ]] )\necho\n", [[1, :dbracket]]],
  ["check after a subshell condition", "if ( true ); then [[ -f x ]]; fi\n", [[1, :dbracket]]],
  ["check after a group condition", "if { true; }; then [[ -f x ]]; fi\n", [[1, :dbracket]]],
  ["check in a group after a pipe", "echo | { [[ -f x ]]; }\n", [[1, :dbracket]]],
  ["check in a function body", "check() {\n  [[ -f x ]]\n}\ncheck\n", [[2, :dbracket]]],
  ["check in a function keyword body", "function check {\n  ! test -f x\n}\n", [[2, :bang]]],
  ["check in a one-line function body", "f() { [[ -f x ]]; }\n", [[1, :dbracket]]],
  ["check in a one-line function keyword body", "function check { ! test -f x; }\n", [[1, :bang]]],
  ["check in a case arm", "case \"$x\" in\n  a|b) [[ -f x ]] ;;\n  *) echo ;;\nesac\n", [[2, :dbracket]]],
  ["check in the last case arm", "case \"$x\" in\n  (a) echo ;;\n  *) [[ -f x ]]\nesac\n", [[3, :dbracket]]],
  ["backgrounded check", "[[ -f x ]] &\nwait\n", [[1, :dbracket]]],
  ["check piped into a command", "[[ -f x ]] | cat\necho\n", [[1, :dbracket]]],
  ["time does not consume", "time [[ -f x ]]\necho\n", [[1, :dbracket]]],
  ["trailing comment", "[[ -f x ]] # comment\necho\n", [[1, :dbracket]]],
  ["after a comment with an apostrophe", "echo a # it's fine\n[[ -f x ]]\necho\n", [[2, :dbracket]]],
  ["after an escaped newline at command position", "echo a; \\\n[[ -f x ]]\necho\n", [[2, :dbracket]]],
  ["multi-line [[ ]] on its first line", "echo a\n[[ -f x &&\n  -f y ]]\necho b\n", [[2, :dbracket]]],
  ["after a here-document", "cat <<'EOF'\n[[ not code ]]\nEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a <<- here-document", "cat <<-EOF\n\tbody\n\tEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after two here-documents on one line", "cat <<A <<\"B\"\na\nA\nb\nB\n(( x ))\n", [[6, :arith]]],
  ["after a multi-line quoted string", "ruby -e '\nputs 1\n'\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a line continuation", "echo a \\\n  b\n[[ -f x ]]\necho\n", [[3, :dbracket]]],
  ["after a GitHub expression", %(echo "${{ inputs.x }}"\n[[ -n "${{ env.Y }}" ]]\necho\n), [[2, :dbracket]]],
  ["after nested substitutions", %(x="$(echo "$(date)")"; [[ -n "$x" ]]\necho\n), [[1, :dbracket]]],
  ["after quotes nested in a quoted substitution", %(echo "$(echo "'")"\n[[ -f x ]]\n), [[2, :dbracket]]],
  ["after an ANSI-C string", "printf $'it\\'s\\n'\n[[ -f x ]]\n", [[2, :dbracket]]],
  ["after an escaped quote", "echo \\\"a\n[[ -f x ]]\n", [[2, :dbracket]]],
  ["after an unquoted bracket expression", "tr -d [[:space:]] <in\n[[ -f x ]]\n", [[2, :dbracket]]],
  ["after an array literal", "args+=(--smoke); [[ -n x ]]\necho\n", [[1, :dbracket]]],
  ["after redirections", "grep -q x <<<\"$y\" 2>&1 >/dev/null; [[ -f x ]]\n", [[1, :dbracket]]],
  ["after a loop header", "for ((i = 0; i < 2; i++)); do :; done; [[ -f x ]]\n", [[1, :dbracket]]],
  ["every unconsumed check", "[[ a ]]\n(( b ))\n! c\n[[ d ]] || exit 1\n", [[1, :dbracket], [2, :arith], [3, :bang]]],
].each { |name, script, expected| expect_scan("reject #{name}", script, expected) }

# Each form consumes the status of its checks, or holds no check.
[
  ["|| group", %([[ -f x ]] || { echo "::error::x"; exit 1; }\n)],
  ["|| on the next line", "[[ -f x ]] ||\n  { echo; exit 1; }\n"],
  ["&& conditional", "[[ -f x ]] && echo found\n"],
  ["&& chain ending in a command", "[[ -f x ]] && [[ -f y ]] && echo both\n"],
  ["(( )) and ! with ||", "(( n > 0 )) || exit 1\n! test -e x || exit 1\n"],
  ["if condition", "if [[ -f x ]]; then echo; fi\n"],
  ["multi-line if condition", "if [[ -f x ]] &&\n   [[ -f y ]]; then\n  echo\nfi\n"],
  ["continued if condition", "if [[ -f x ]] \\\n  && [[ -f y ]]\nthen :; fi\n"],
  ["elif condition", "if a; then :; elif [[ -f x ]]; then :; fi\n"],
  ["while and until conditions", "while [[ -f x ]]; do sleep 1; done\nuntil test -f y && ! test -f x; do :; done\n"],
  ["negated if condition", "if ! grep -q x f; then exit 1; fi\n"],
  ["group and subshell in a condition", "if { [[ -f x ]]; }; then :; fi\nwhile ( (( n )) ); do :; done\n"],
  ["checks quoted as arguments", %(echo '[[ -f x ]]' "! x" '(( 1 ))'\n)],
  ["! as an argument", "find . ! -name x -print\n"],
  ["! inside [[ ]]", %([[ ! -e "$p" && ! -L "$p" ]] || exit 1\n)],
  ["]] inside quotes", %([[ "$x" == " ]] " ]] || exit 1\n)],
  ["comments", "# [[ -f x ]]\necho x # ! y\n"],
  ["here-document bodies", "python3 - <<'PY'\nprint([[1, 2]])\n! not shell\nPY\ncat <<EOF\n(( x ))\nEOF\ncat <<\\E\n[[ y ]]\nE\n"],
  ["multi-line quoted programs", "ruby -e '\n  [[ x ]]\n  ! y\n'\njq -n \"\n  [[ 1 ]]\n\"\n"],
  ["arithmetic expansion and for header", "for ((i = 0; i < 2; i++)); do echo $((i + 1)); done\n"],
  ["array literals", %(args=(--a "b c"); args+=(--smoke)\n)],
  ["multi-line array literal", %(find_args=(\n  .\n  ! -name x\n)\nfind "${find_args[@]}"\n)],
  ["case patterns", "case \"$x\" in\n  a|b) echo ;;\n  (c) echo ;;\n  *) ;;\nesac\n"],
  ["case without a final ;; in an if body", "if a; then\n  case \"$x\" in\n    *) echo\n  esac\nelif [[ -f x ]]; then\n  :\nfi\n"],
  ["function definitions", "f() { echo; }\nfunction g { echo; }\nfunction h() { echo; }\n"],
  ["list in a command substitution", "x=$(cd a; ! true)\n"],
  ["list in backquotes", "x=`cd a; ! true`\n"],
  ["process substitution", "diff <(echo a) <(echo b) >(cat)\n"],
  ["list in a process substitution", "diff <(echo a; ! true) x\n"],
  ["GitHub expression in a condition", "if [[ '${{ steps.x.outputs.mode }}' == 'full' ]]; then echo; fi\n"],
  ["pipeline that ends in [[ ]]", "printf x | [[ -t 0 ]]\n"],
].each { |name, script| expect_scan("accept #{name}", script, []) }

Dir.mktmpdir("workflow-shell-checks-") do |directory|
  workflows = File.join(directory, "workflows")
  Dir.mkdir(workflows)
  File.write(File.join(workflows, "fixture.yml"), <<~'YAML')
    name: Fixture
    on: workflow_dispatch
    jobs:
      build:
        runs-on: macos-26
        timeout-minutes: 5
        steps:
          - name: Block scalar
            run: |
              set -euo pipefail
              [[ -n "$HOME" ]]
              echo done
          - run: "! false"
          - &shared
            name: Anchored step
            run: |-
              (( 0 ))
          - *shared
          - name: Python is not bash
            shell: python
            run: |
              ! x
          - name: Explicit bash
            shell: bash --noprofile --norc -eo pipefail {0}
            run: |
              [[ -d / ]]
              echo
      other:
        runs-on: ubuntu-latest
        timeout-minutes: 5
        defaults:
          run:
            shell: pwsh
        steps:
          - run: |
              ! $true
  YAML
  findings = WorkflowShellChecks.check_file(File.join(workflows, "fixture.yml"))
  expected = [[11, :dbracket], [13, :bang], [17, :arith], [26, :dbracket]]
  actual = findings.findings.map { |_, line, kind| [line, kind] }
  FAILURES << "fixture findings: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
  FAILURES << "fixture run blocks: expected 4, got #{findings.run_blocks}" unless findings.run_blocks == 4

  _, error, status = run_checker(workflows)
  FAILURES << "fixture CLI must exit 1, got #{status.exitstatus}" unless status.exitstatus == 1
  expected.each do |line, _|
    FAILURES << "fixture CLI must name fixture.yml:#{line}" unless error.include?("fixture.yml:#{line}: ")
  end

  File.write(File.join(workflows, "fixture.yml"), "on: push\njobs:\n  a:\n    steps:\n      - run: |\n          [[ -d / ]] || exit 1\n")
  output, _, status = run_checker(workflows)
  FAILURES << "clean fixture must pass, got #{status.exitstatus}" unless status.success? && output.include?("1 bash run blocks")

  File.write(File.join(workflows, "fixture.yml"), "on: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v1\n")
  _, error, status = run_checker(workflows)
  FAILURES << "a directory without run blocks must fail as vacuous" unless status.exitstatus == 1 && error.include?("vacuous")

  File.write(File.join(workflows, "fixture.yml"), "jobs: [unclosed\n")
  _, error, status = run_checker(workflows)
  FAILURES << "invalid YAML must fail" unless status.exitstatus == 1 && error.include?("Cannot read")

  _, _, status = run_checker(File.join(directory, "missing"))
  FAILURES << "a missing directory must exit 2" unless status.exitstatus == 2

  # Reverting any check the repository's workflows consume with `|| { …; exit 1; }`
  # must fail at that line.
  converted = /\A(\s*\[\[ .+ \]\]) \|\| \{ .*; exit 1; \}\n\z/
  mutated_files = []
  Dir.glob(File.join(ROOT, ".github", "workflows", "*.{yml,yaml}")).sort.each do |source|
    lines = File.readlines(source)
    copy = File.join(directory, File.basename(source))
    File.write(copy, lines.join)
    baseline = WorkflowShellChecks.check_file(copy).findings
    FAILURES << "#{File.basename(source)} must pass before its checks are reverted: #{baseline.inspect}" unless baseline.empty?
    lines.each_with_index do |line, index|
      match = converted.match(line)
      next unless match

      File.write(copy, (lines[0...index] + ["#{match[1]}\n"] + lines[(index + 1)..-1]).join)
      reverted = WorkflowShellChecks.check_file(copy).findings.map { |_, number, kind| [number, kind] }
      unless reverted == [[index + 1, :dbracket]]
        FAILURES << "reverting #{File.basename(source)}:#{index + 1} must be found there, got #{reverted.inspect}"
      end
      mutated_files << File.basename(source)
    end
  end
  %w[cd.yml release-evidence.yml release-preflight.yml].each do |name|
    FAILURES << "no converted check in #{name} was reverted" unless mutated_files.include?(name)
  end
end

unless FAILURES.empty?
  FAILURES.each { |failure| warn "[workflow-shell-checks-selftest] #{failure}" }
  exit 1
end
puts "[workflow-shell-checks-selftest] All checks passed"
