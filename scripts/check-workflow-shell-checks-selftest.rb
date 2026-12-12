#!/usr/bin/env ruby
# frozen_string_literal: true

# Negative and positive controls for check-workflow-shell-checks.rb: shell
# forms it must reject or accept, the workflow-file mapping of its findings,
# its command-line exit statuses, and a reversion of every consumed check in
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

# The row of a file's lines and the column that an offset into the text of a
# literal run block falls on.
def literal_position(run, lines, offset)
  before = run.value[0...offset]
  row = before.count("\n")
  column = offset - (before.rindex("\n") || -1) - 1
  file_row = run.start_line + 1 + row
  indent = lines[file_row].chomp.length - run.value.lines[row].chomp.length
  [file_row, indent + column]
end

# Makes each `[[ ]]` or `(( ))` whose status `&&` or `||` consumes in the
# literal bash run blocks of a workflow file unconsumed, one at a time, by
# writing `; :` right after it and its redirections, and expects the checker
# to find it at its line. The checks come from the checker's lexer, so text in
# here-documents and strings is never changed, and the consumer may be written
# any way.
# Returns the number of checks reverted.
def revert_consumed_checks(source, directory)
  name = File.basename(source)
  lines = File.readlines(source)
  copy = File.join(directory, name)
  File.write(copy, lines.join)
  baseline = WorkflowShellChecks.check_file(copy).findings
  FAILURES << "#{name} must pass before its checks are reverted: #{baseline.inspect}" unless baseline.empty?
  reverted = 0
  WorkflowShellChecks.bash_run_blocks(source).each do |run|
    next unless run.style == Psych::Nodes::Scalar::LITERAL

    tokens = WorkflowShellChecks::Lexer.new(run.value).tokens
    tokens.each_with_index do |check, index|
      next unless %i[dbracket arith].include?(check.kind)

      # The redirections of a check belong to its command.
      last = index
      last += 1 while tokens[last + 1]&.kind == :redirection
      following = tokens[last + 1]
      next unless following&.kind == :op && %w[&& ||].include?(following.text)
      # Cutting `&&` or `||` off does not make a check after `!` or `|`
      # inert: `!` decides the status of its pipeline, and a failed pipeline
      # that a check ends stops the step. A newline after `|` goes on with
      # the pipeline.
      previous = tokens[0...index].rindex { |token| token.kind != :newline }
      next if previous && ["!", "|", "|&"].include?(tokens[previous].text)

      row, column = literal_position(run, lines, tokens[last].offset + tokens[last].text.length)
      mutated = lines.dup
      mutated[row] = mutated[row].dup.insert(column, "; :")
      File.write(copy, mutated.join)
      line = run.start_line + 1 + check.line
      actual = WorkflowShellChecks.check_file(copy).findings.map { |_, number, kind| [number, kind] }
      FAILURES << "reverting #{name}:#{line} must be found there, got #{actual.inspect}" unless actual == [[line, check.kind]]
      reverted += 1
    end
  end
  reverted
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
  ["check after a group condition without a separator", "if { true; } then [[ -f x ]]; fi\n", [[1, :dbracket]]],
  ["check in a group after a pipe", "echo | { [[ -f x ]]; }\n", [[1, :dbracket]]],
  ["check in a function body", "check() {\n  [[ -f x ]]\n}\ncheck\n", [[2, :dbracket]]],
  ["check in a function keyword body", "function check {\n  ! test -f x\n}\n", [[2, :bang]]],
  ["check in a one-line function body", "f() { [[ -f x ]]; }\n", [[1, :dbracket]]],
  ["check in a one-line function keyword body", "function check { ! test -f x; }\n", [[1, :bang]]],
  ["check in a case arm", "case \"$x\" in\n  a|b) [[ -f x ]] ;;\n  *) echo ;;\nesac\n", [[2, :dbracket]]],
  ["check in the last case arm", "case \"$x\" in\n  (a) echo ;;\n  *) [[ -f x ]]\nesac\n", [[3, :dbracket]]],
  ["backgrounded check", "[[ -f x ]] &\nwait\n", [[1, :dbracket]]],
  ["check piped into a command", "[[ -f x ]] | cat\necho\n", [[1, :dbracket]]],
  ["check piped into a command whose status is consumed", "[[ a == b ]] | true || exit 1\n", [[1, :dbracket]]],
  ["check in the middle of a pipeline", "echo | [[ -t 0 ]] | cat || exit 1\n", [[1, :dbracket]]],
  ["check piped on a continued line", "true |\n  (( n )) |& cat || exit 1\n", [[2, :arith]]],
  ["check overwritten in an if condition", "if [[ a == b ]]; true; then echo; fi\n", [[1, :dbracket]]],
  ["! overwritten in a while condition", %(while ! read -r x\n  test -n "$x"\ndo :; done\n), [[1, :bang]]],
  ["check that ends an && list overwritten in a condition", "if a && [[ b ]]; c; then :; fi\n", [[1, :dbracket]]],
  ["pipeline check overwritten in a condition", "if true | [[ a ]]; true; then :; fi\n", [[1, :dbracket]]],
  ["check piped in a condition", "if [[ a ]] | cat; then :; fi\n", [[1, :dbracket]]],
  ["backgrounded check in a condition", "if [[ a ]] & then :; fi\n", [[1, :dbracket]]],
  ["check overwritten in a group in a condition", "if { [[ a ]]; b; }; then :; fi\n", [[1, :dbracket]]],
  ["group check overwritten in a condition", "if { [[ a ]]; }; true; then :; fi\n", [[1, :dbracket]]],
  ["subshell check overwritten in an elif condition", "if a; then :; elif ( (( n )) ); b; then :; fi\n", [[1, :arith]]],
  ["time does not consume", "time [[ -f x ]]\necho\n", [[1, :dbracket]]],
  ["time -p does not consume", "time -p [[ -f x ]]\necho\n", [[1, :dbracket]]],
  ["for name do", "for x do [[ a == b ]]; done\n", [[1, :dbracket]]],
  ["arithmetic for do", "for ((i = 0; i < 1; i++)) do (( i )); done\n", [[1, :arith]]],
  ["check after an argument [[", "echo [[\n[[ a == b ]]\necho\n", [[2, :dbracket]]],
  ["! before a subshell without a blank", "!(false)\necho\n", [[1, :bang]]],
  ["check overwritten by a redirection in a condition", "if [[ a == b ]]; >/dev/null; then echo; fi\n", [[1, :dbracket]]],
  ["trailing comment", "[[ -f x ]] # comment\necho\n", [[1, :dbracket]]],
  ["after a comment with an apostrophe", "echo a # it's fine\n[[ -f x ]]\necho\n", [[2, :dbracket]]],
  ["after an escaped newline at command position", "echo a; \\\n[[ -f x ]]\necho\n", [[2, :dbracket]]],
  ["multi-line [[ ]] on its first line", "echo a\n[[ -f x &&\n  -f y ]]\necho b\n", [[2, :dbracket]]],
  ["after a here-document", "cat <<'EOF'\n[[ not code ]]\nEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a <<- here-document", "cat <<-EOF\n\tbody\n\tEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after two here-documents on one line", "cat <<A <<\"B\"\na\nA\nb\nB\n(( x ))\n", [[6, :arith]]],
  ["after a here-document whose quoted delimiter holds a quote", "cat <<'A\"B'\nbody\nA\"B\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a here-document whose delimiter escapes a quote", "cat <<A\\\"B\nbody\nA\"B\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a here-document whose double-quoted delimiter keeps a backslash", "cat <<\"A\\xB\"\nbody\nA\\xB\n[[ -f x ]]\n", [[4, :dbracket]]],
  ["after a here-document with an ANSI-C quoted delimiter", "cat <<$'A'\nbody\nA\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a here-document with a non-ASCII delimiter", "cat <<ÉOF\nbody\nÉOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a here-document whose ANSI-C delimiter has escapes", "cat <<$'\\x45O\\106'\nbody\nEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a here-document whose delimiter line is continued", "cat <<EOF\nbody\nEO\\\nF\n[[ -f x ]]\necho\n", [[5, :dbracket]]],
  ["after a here-document whose line continues into its delimiter", "cat <<EOF\nabc\\\nEOF\n[[ not code ]]\nEOF\n[[ -f x ]]\necho\n", [[6, :dbracket]]],
  ["after a <<- here-document whose continued line keeps its tab", "cat <<-EOF\n\tEO\\\n\tF\n[[ not code ]]\nEOF\n[[ -f x ]]\n", [[6, :dbracket]]],
  ["after a quoted here-document whose line ends in a backslash", "cat <<'EOF'\nabc\\\nEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a here-document line that ends in an escaped backslash", "cat <<EOF\nabc\\\\\nEOF\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a multi-line quoted string", "ruby -e '\nputs 1\n'\n[[ -f x ]]\necho\n", [[4, :dbracket]]],
  ["after a line continuation", "echo a \\\n  b\n[[ -f x ]]\necho\n", [[3, :dbracket]]],
  ["after a GitHub expression", %(echo "${{ inputs.x }}"\n[[ -n "${{ env.Y }}" ]]\necho\n), [[2, :dbracket]]],
  ["after nested substitutions", %(x="$(echo "$(date)")"; [[ -n "$x" ]]\necho\n), [[1, :dbracket]]],
  ["after quotes nested in a quoted substitution", %(echo "$(echo "'")"\n[[ -f x ]]\n), [[2, :dbracket]]],
  ["after a case pattern in a quoted substitution", "echo \"$(case x in x) printf '%s' '\"';; esac)\"\n[[ a == b ]]\necho\n", [[2, :dbracket]]],
  ["after an extglob case pattern in a quoted substitution", "echo \"$(case x in @(x|y)) printf '%s' '\"';; esac)\"\n[[ a == b ]]\necho\n", [[2, :dbracket]]],
  ["after a quoted brace in a parameter expansion", "x=${x:-'}'}; [[ a == b ]]; echo\n", [[1, :dbracket]]],
  ["after a quoted brace in a double-quoted parameter expansion", "x=\"${x:-'}\"'}\"; [[ a == b ]]; echo\n", [[1, :dbracket]]],
  ["after an ANSI-C quote in a parameter expansion", "x=${x:-$'a\\'b'}; [[ a == b ]]; echo\n", [[1, :dbracket]]],
  ["after a quoted double quote in a parameter expansion in POSIX mode", "set -o posix\nx=\"${x:-'\"'}\"\n[[ a == b ]]\necho\n", [[3, :dbracket]]],
  ["after a here-document in a substitution", "x=$(cat <<'EOF'\nit's ) here\nEOF\n)\n[[ -f x ]]\necho\n", [[5, :dbracket]]],
  ["after a comment in a substitution", "x=$(echo a # it's\n)\n[[ -f x ]]\necho\n", [[3, :dbracket]]],
  ["after a here-document that its substitution ends before", "x=$(cat <<EOF)\n[[ -f x ]]\nEOF\necho\n", [[2, :dbracket]]],
  ["after a here-document in a process substitution", "diff <(cat <<'EOF'\nit's\nEOF\n) f\n[[ -f x ]]\n", [[5, :dbracket]]],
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
  ["check redirected without a blank", "[[ a == b ]]>/dev/null || exit 1\n"],
  ["redirected checks", "[[ a == b ]] 2>&1 </dev/null || exit 1\n(( n ))>/dev/null || exit 1\n"],
  ["redirected check in a condition", "if [[ a ]] 2>/dev/null; then :; fi\n"],
  ["comment inside [[ ]]", "[[ a == b # comment ]]\n ]] || echo handled\n"],
  ["$# inside [[ ]]", "[[ $# -eq 0 ]] || exit 1\n"],
  ["escaped blank before # inside [[ ]]", "[[ x == x\\ # ]] || echo handled\n"],
  ["escaped blank before ]] inside [[ ]]", "[[ a == a\\ ]]\n ]] || echo handled\n"],
  ["backslash-newline inside a word before # in [[ ]]", "[[ x == x\\\n# ]] || echo handled\n"],
  ["backslash-newline after a blank before # in [[ ]]", "[[ x == x \\\n# ]]\n ]] || echo handled\n"],
  ["]] right after a parenthesis", "[[ ( a == b )]] || exit 1\n"],
  ["pipeline continued after a pipe", "! true |\n  cat || echo handled\n! false | # comment\n\n  cat || exit 1\n"],
  ["pipeline continued after a here-document", "! cat <<EOF |\nbody\nEOF\n  grep -q x || exit 1\n"],
  ["if condition", "if [[ -f x ]]; then echo; fi\n"],
  ["multi-line if condition", "if [[ -f x ]] &&\n   [[ -f y ]]; then\n  echo\nfi\n"],
  ["continued if condition", "if [[ -f x ]] \\\n  && [[ -f y ]]\nthen :; fi\n"],
  ["elif condition", "if a; then :; elif [[ -f x ]]; then :; fi\n"],
  ["while and until conditions", "while [[ -f x ]]; do sleep 1; done\nuntil test -f y && ! test -f x; do :; done\n"],
  ["negated if condition", "if ! grep -q x f; then exit 1; fi\n"],
  ["checks joined in a condition", "if [[ a ]] && [[ b ]] || [[ c ]]; then :; fi\n"],
  ["check after other commands of a condition", "while read -r x; [[ -n $x ]]; do :; done\n"],
  ["group and subshell in a condition", "if { [[ -f x ]]; }; then :; fi\nwhile ( (( n )) ); do :; done\n"],
  ["group in a condition consumed by &&", "if { [[ a ]]; } && b; then :; fi\n"],
  ["subshell that ends a condition", "until ( true; (( n )) ); do :; done\n"],
  ["then right after a group", "if { [[ a ]]; } then :; fi\n"],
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
      scripts:
        runs-on: ubuntu-latest
        timeout-minutes: 5
        defaults:
          run:
            shell: python
        steps:
          - name: Shared script, first used where Python runs it
            run: &shared_script |
              [[ -n "$HOME" ]]
              echo shared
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
          - name: Shared script under bash
            run: *shared_script
          - name: Folded block
            run: >
              echo setup;
              [[ -d / ]]
          - name: Escaped newline
            run: "echo a\n[[ -d / ]]"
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
  expected = [[22, :dbracket], [24, :bang], [28, :arith], [37, :dbracket], [13, :dbracket], [42, :dbracket], [46, :dbracket]]
  actual = findings.findings.map { |_, line, kind| [line, kind] }
  FAILURES << "fixture findings: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
  FAILURES << "fixture run blocks: expected 7, got #{findings.run_blocks}" unless findings.run_blocks == 7
  notes = findings.findings.map(&:last)
  folded_note = "line 1 of the folded text of the run block that starts here"
  FAILURES << "fixture notes: only the folded block needs one, got #{notes.inspect}" unless notes == [nil] * 5 + [folded_note, nil]

  _, error, status = run_checker(workflows)
  FAILURES << "fixture CLI must exit 1, got #{status.exitstatus}" unless status.exitstatus == 1
  expected.each do |line, _|
    FAILURES << "fixture CLI must name fixture.yml:#{line}" unless error.include?("fixture.yml:#{line}: ")
  end
  FAILURES << "fixture CLI must place the folded check" unless error.include?("fixture.yml:42: #{folded_note}: ")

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

  # The reversion changes code only: a guard quoted in a here-document stays,
  # a guard whose `||` ends its line or follows redirections is reverted like
  # any other, and a check that ends a pipeline is left alone.
  reversions = File.join(directory, "reversions")
  Dir.mkdir(reversions)
  guards = File.join(directory, "guards.yml")
  File.write(guards, <<~'YAML')
    on: push
    jobs:
      a:
        runs-on: macos-26
        steps:
          - run: |
              cat >script.sh <<'EOF'
              [[ -n "$1" ]] || { echo "::error::example"; exit 1; }
              EOF
              [[ -d / ]] ||
                { echo "::error::missing root"; exit 1; }
              (( 1 )) && echo ok
              [[ -d / ]] >/dev/null 2>&1 || { echo "::error::redirected"; exit 1; }
              true |
                [[ -d / ]] || exit 1
  YAML
  reverted = revert_consumed_checks(guards, reversions)
  FAILURES << "the guard fixture must revert its 3 checks, reverted #{reverted}" unless reverted == 3

  # Reverting any consumed check in the repository's workflows must fail at
  # that check; each workflow that guards release evidence has such checks.
  Dir.glob(File.join(ROOT, ".github", "workflows", "*.{yml,yaml}")).sort.each do |source|
    reverted = revert_consumed_checks(source, reversions)
    if %w[cd.yml release-evidence.yml release-preflight.yml].include?(File.basename(source)) && reverted.zero?
      FAILURES << "no consumed check in #{File.basename(source)} was reverted"
    end
  end
end

unless FAILURES.empty?
  FAILURES.each { |failure| warn "[workflow-shell-checks-selftest] #{failure}" }
  exit 1
end
puts "[workflow-shell-checks-selftest] All checks passed"
