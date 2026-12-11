#!/usr/bin/env ruby
# frozen_string_literal: true

# Every `[[ … ]]`, `(( … ))` and `!`-negated command in a workflow run block
# must consume its own status.
#
# GitHub runs a run block with `bash -e`. Bash 3.2.57, the only bash on the
# macos-26 and xcode-27 runner images, does not stop at a failed `[[ ]]` or
# `(( ))` unless it is the last command of the script, a function or a
# subshell, and no bash stops at a failed `!` command. A check whose status
# nothing consumes therefore lets its step continue. A check consumes its
# status in an if/elif/while/until condition or when `&&` or `||` follows it:
#
#   [[ … ]] || { echo "::error::<what failed>"; exit 1; }
#
# One rule covers every bash run block, also its last command and jobs on
# Linux runners, so a check keeps failing its step when a line is appended
# after it or its job moves to another runner. A check that ends a `{ }`
# group, a subshell or a compound body is rejected even when that compound's
# own status is consumed; put the `||` on the check itself.
#
# The scan splits the script the way bash does: quoted strings, expansions,
# comments, here-document bodies, redirection targets, array literals, loop
# headers and case patterns are not commands. Text inside `$( )`, backquotes,
# or strings passed to `eval` or `bash -c` is not scanned.

require "psych"

module WorkflowShellChecks
  REMEDIES = {
    dbracket: "a failed [[ ]] does not stop the step under bash 3.2, the bash of the macOS runners; " \
      'write `[[ … ]] || { echo "::error::<what failed>"; exit 1; }`',
    arith: "a failed (( )) does not stop the step under bash 3.2, the bash of the macOS runners; " \
      'write `(( … )) || { echo "::error::<what failed>"; exit 1; }`',
    bang: "no bash stops a step at a failed !-negated command; " \
      'write `if <command>; then echo "::error::<what failed>"; exit 1; fi`',
  }.freeze

  Token = Struct.new(:kind, :text, :line)

  # Splits a script into words, operators, newlines, redirections (each with
  # its target), `[[ … ]]` and `(( … ))` commands. A here-document body is
  # skipped after the newline that ends the line of its operator.
  class Lexer
    OPERATORS = [";;&", ";;", ";&", ";", "&&", "||", "|&", "|", "&", "(", ")"].freeze
    REDIRECTIONS = ["<<<", "<<-", "<<", "<&", "<>", "<", ">>", ">&", ">|", ">", "&>>", "&>"].freeze
    METACHARACTERS = " \t\n;&|()<>"
    ASSIGNMENT_PREFIX = /\A[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\+?=\z/.freeze

    def initialize(text)
      @text = text
      @index = 0
      @line = 1
      @heredocs = []
      @tokens = []
    end

    def tokens
      loop do
        skip_blanks
        break if @index >= @text.length

        if @text[@index] == "\n"
          @tokens << Token.new(:newline, "\n", @line)
          advance
          skip_heredoc_bodies
        elsif @text[@index] == "#"
          advance while @index < @text.length && @text[@index] != "\n"
        elsif at?("<(") || at?(">(")
          scan_word
        elsif (redirection = REDIRECTIONS.find { |candidate| at?(candidate) })
          scan_redirection(redirection)
        elsif at?("((")
          line = @line
          start = @index
          skip_balanced("(", ")")
          @tokens << Token.new(:arith, @text[start...@index], line)
        elsif (operator = OPERATORS.find { |candidate| at?(candidate) })
          @tokens << Token.new(:op, operator, @line)
          advance(operator.length)
        elsif at?("[[") && blank_or_end?(@index + 2)
          scan_double_bracket
        else
          scan_word
        end
      end
      @tokens
    end

    private

    def at?(string)
      @text[@index, string.length] == string
    end

    def blank_or_end?(index)
      index >= @text.length || " \t\n".include?(@text[index])
    end

    def advance(count = 1)
      count.times do
        break if @index >= @text.length

        @line += 1 if @text[@index] == "\n"
        @index += 1
      end
    end

    def skip_blanks
      loop do
        if @index < @text.length && " \t".include?(@text[@index])
          advance
        elsif at?("\\\n")
          advance(2)
        else
          break
        end
      end
    end

    def skip_heredoc_bodies
      until @heredocs.empty?
        delimiter, strip_tabs = @heredocs.shift
        while @index < @text.length
          line_end = @text.index("\n", @index) || @text.length
          body_line = @text[@index...line_end]
          body_line = body_line.sub(/\A\t+/, "") if strip_tabs
          advance(line_end - @index + 1)
          break if body_line == delimiter
        end
      end
    end

    # A redirection becomes one token with its target, so the target is never
    # read as a command. `<<` and `<<-` register the here-document they open.
    def scan_redirection(operator)
      line = @line
      start = @index
      advance(operator.length)
      advance while @index < @text.length && " \t".include?(@text[@index])
      target = read_word
      @heredocs << [target.delete("'\"\\"), operator == "<<-"] if ["<<", "<<-"].include?(operator)
      @tokens << Token.new(:redirection, @text[start...@index], line)
    end

    def scan_word
      line = @line
      start = @index
      text = read_word
      # Every metacharacter has its own branch in #tokens; fail instead of
      # looping if a change breaks that.
      raise "cannot read a shell word at line #{line}" if @index == start

      @tokens << Token.new(:word, text, line)
    end

    # Reads one shell word. Quoted strings, expansions, process substitutions
    # and `name=(…)` array literals are part of it.
    def read_word
      start = @index
      while @index < @text.length
        character = @text[@index]
        if character == "\\"
          advance(2)
        elsif character == "'"
          skip_single_quoted
        elsif character == '"'
          skip_double_quoted
        elsif character == "`"
          skip_backquoted
        elsif character == "$"
          skip_dollar(ansi_c: true)
        elsif @index == start && (at?("<(") || at?(">("))
          advance
          skip_balanced("(", ")")
        elsif character == "(" && @text[start...@index].match?(ASSIGNMENT_PREFIX)
          skip_balanced("(", ")")
        elsif METACHARACTERS.include?(character)
          break
        else
          advance
        end
      end
      @text[start...@index]
    end

    def skip_single_quoted
      advance
      advance while @index < @text.length && @text[@index] != "'"
      advance
    end

    def skip_escaped_until(terminator)
      while @index < @text.length && @text[@index] != terminator
        advance(@text[@index] == "\\" ? 2 : 1)
      end
      advance
    end

    def skip_double_quoted
      advance
      while @index < @text.length && @text[@index] != '"'
        case @text[@index]
        when "\\" then advance(2)
        when "`" then skip_backquoted
        when "$" then skip_dollar(ansi_c: false)
        else advance
        end
      end
      advance
    end

    def skip_backquoted
      advance
      skip_escaped_until("`")
    end

    def skip_dollar(ansi_c:)
      if at?("$(")
        advance
        skip_balanced("(", ")")
      elsif at?("${")
        advance
        skip_balanced("{", "}")
      elsif ansi_c && at?("$'")
        advance(2)
        skip_escaped_until("'")
      else
        advance
      end
    end

    # Skips from an opening character to its match, past nested quotes and
    # expansions. Single quotes are literal inside `${ }`.
    def skip_balanced(open, close)
      depth = 0
      while @index < @text.length
        character = @text[@index]
        if character == "\\"
          advance(2)
        elsif character == "'" && open == "("
          skip_single_quoted
        elsif character == '"'
          skip_double_quoted
        elsif character == "`"
          skip_backquoted
        elsif character == "$"
          skip_dollar(ansi_c: open == "(")
        else
          depth += 1 if character == open
          depth -= 1 if character == close
          advance
          return if depth.zero?
        end
      end
    end

    # `[[ … ]]` ends at a `]]` word. `&&`, `||`, `<`, `>` and parentheses
    # inside it are part of the expression.
    def scan_double_bracket
      line = @line
      start = @index
      advance(2)
      while @index < @text.length
        character = @text[@index]
        if at?("]]") && " \t\n".include?(@text[@index - 1]) &&
            (@index + 2 >= @text.length || " \t\n;&|)".include?(@text[@index + 2]))
          advance(2)
          break
        elsif character == "\\"
          advance(2)
        elsif character == "'"
          skip_single_quoted
        elsif character == '"'
          skip_double_quoted
        elsif character == "`"
          skip_backquoted
        elsif character == "$"
          skip_dollar(ansi_c: true)
        else
          advance
        end
      end
      @tokens << Token.new(:dbracket, @text[start...@index], line)
    end
  end

  Frame = Struct.new(:kind, :part, :pipeline)
  Pipeline = Struct.new(:line, :kind, :negated)

  # Follows reserved words only as far as needed to know whether a pipeline
  # stands in a condition, ends with `&&` or `||`, or ends otherwise.
  class Parser
    SEPARATORS = [";", "&"].freeze
    CASE_TERMINATORS = [";;", ";&", ";;&"].freeze

    attr_reader :findings

    def initialize(tokens)
      @tokens = tokens
      @findings = []
      @frames = [Frame.new(:script, :body, nil)]
      @command_position = true
      @index = 0
      parse
    end

    private

    def frame
      @frames.last
    end

    def parse
      while @index < @tokens.length
        token = @tokens[@index]
        case token.kind
        when :newline then separator
        when :op then operator(token)
        when :dbracket, :arith then check_command(token)
        when :word then word(token)
        end
        @index += 1
      end
      until @frames.length == 1
        finish(consumed: false)
        @frames.pop
      end
      finish(consumed: false)
    end

    def start_pipeline(line, kind)
      if frame.pipeline.nil?
        frame.pipeline = Pipeline.new(line, kind, false)
      elsif frame.pipeline.kind.nil?
        frame.pipeline.kind = kind
      end
    end

    # Records the current pipeline of the innermost frame when it is a check
    # whose status nothing consumes. The first command of a pipeline decides:
    # piped into another command, a check loses its status without pipefail.
    def finish(consumed:)
      pipeline = frame.pipeline
      frame.pipeline = nil
      return if pipeline.nil? || consumed || frame.part == :condition

      if pipeline.negated
        @findings << [pipeline.line, :bang]
      elsif %i[dbracket arith].include?(pipeline.kind)
        @findings << [pipeline.line, pipeline.kind]
      end
    end

    def open_frame(kind, part, line)
      start_pipeline(line, :compound)
      @frames << Frame.new(kind, part, nil)
    end

    def close_frame
      finish(consumed: false)
      @frames.pop if @frames.length > 1
      @command_position = false
    end

    # A group or subshell inside a condition belongs to that condition.
    def nested_part
      frame.part == :condition ? :condition : :body
    end

    def separator
      return if %i[subject pattern].include?(frame.part)

      finish(consumed: false)
      @command_position = true
    end

    def operator(token)
      case token.text
      when *SEPARATORS then separator
      when *CASE_TERMINATORS
        finish(consumed: false)
        frame.part = :pattern if frame.kind == :case
      when "&&", "||"
        finish(consumed: true)
        @command_position = true
      when "|", "|&"
        @command_position = true
      when "(" then open_parenthesis(token)
      when ")" then close_parenthesis
      end
    end

    def open_parenthesis(token)
      return if frame.part == :pattern

      if @command_position
        open_frame(:subshell, nested_part, token.line)
      elsif @tokens[@index + 1]&.text == ")"
        # `name()` defines a function; its body follows.
        frame.pipeline.kind = :compound if frame.pipeline
        @index += 1
        @command_position = true
      end
    end

    def close_parenthesis
      if frame.part == :pattern
        frame.part = :body
        @command_position = true
      elsif frame.kind == :subshell
        close_frame
      end
    end

    def check_command(token)
      return unless @command_position && %i[body condition].include?(frame.part)

      start_pipeline(token.line, token.kind)
      @command_position = false
    end

    def word(token)
      case frame.part
      when :subject
        frame.part = :pattern if token.text == "in"
      when :pattern
        close_frame if token.text == "esac"
      else
        reserved_word_or_command(token) if @command_position
      end
    end

    def reserved_word_or_command(token)
      case token.text
      when "!"
        start_pipeline(token.line, nil)
        frame.pipeline.negated = true
      when "time" then start_pipeline(token.line, nil)
      when "if" then open_frame(:if, :condition, token.line)
      when "while", "until" then open_frame(:loop, :condition, token.line)
      when "for", "select"
        # Words up to `do` are a loop header, not commands.
        open_frame(:loop, :body, token.line)
        @command_position = false
      when "case"
        open_frame(:case, :subject, token.line)
        @command_position = false
      when "{" then open_frame(:group, nested_part, token.line)
      when "then", "else" then switch_part(:if, :body)
      when "elif" then switch_part(:if, :condition)
      when "do" then switch_part(:loop, :body)
      when "fi" then close_frame if frame.kind == :if
      when "done" then close_frame if frame.kind == :loop
      when "esac" then close_frame if frame.kind == :case
      when "}" then close_frame if frame.kind == :group
      when "function"
        # `function name [()]` defines a function; its body follows.
        start_pipeline(token.line, :compound)
        @index += 1
        @index += 2 if @tokens[@index + 1]&.text == "(" && @tokens[@index + 2]&.text == ")"
      else
        start_pipeline(token.line, :simple)
        @command_position = false
      end
    end

    def switch_part(kind, part)
      return unless frame.kind == kind

      finish(consumed: false)
      frame.part = part
    end
  end

  # Returns [line, kind] for every `[[ ]]`, `(( ))` or `!` command of a script
  # whose status nothing consumes. Lines count from 1.
  def self.scan(text)
    Parser.new(Lexer.new(text).tokens).findings
  end

  Report = Struct.new(:findings, :run_blocks)

  # Scans the bash run blocks of a workflow file. Each finding is
  # [path, line in the file, kind].
  def self.check_file(path)
    report = Report.new([], 0)
    Psych.parse_stream(File.read(path)).children.each do |document|
      anchors = {}
      collect_anchors(document.root, anchors)
      root = resolve(document.root, anchors)
      workflow_shell = default_shell(root, anchors)
      seen = {}
      pairs(value_for(root, "jobs", anchors)).each do |_, job_node|
        job = resolve(job_node, anchors)
        job_shell = default_shell(job, anchors) || workflow_shell
        steps = value_for(job, "steps", anchors)
        next unless steps.is_a?(Psych::Nodes::Sequence)

        steps.children.each do |step_node|
          step = resolve(step_node, anchors)
          run = value_for(step, "run", anchors)
          next unless run.is_a?(Psych::Nodes::Scalar) && !seen.key?(run.object_id)

          seen[run.object_id] = true
          next unless bash?(shell_of(step, anchors) || job_shell)

          report.run_blocks += 1
          # A block scalar's text starts on the line after its indicator.
          block = [Psych::Nodes::Scalar::LITERAL, Psych::Nodes::Scalar::FOLDED].include?(run.style)
          first_line = run.start_line + (block ? 2 : 1)
          scan(run.value).each { |line, kind| report.findings << [path, first_line + line - 1, kind] }
        end
      end
    end
    report
  end

  def self.bash?(shell)
    shell.nil? || %w[bash sh].include?(File.basename(shell.split.first.to_s))
  end

  def self.default_shell(node, anchors)
    shell_of(value_for(value_for(node, "defaults", anchors), "run", anchors), anchors)
  end

  def self.shell_of(node, anchors)
    shell = value_for(node, "shell", anchors)
    shell.is_a?(Psych::Nodes::Scalar) ? shell.value : nil
  end

  def self.pairs(node)
    node.is_a?(Psych::Nodes::Mapping) ? node.children.each_slice(2).to_a : []
  end

  def self.value_for(node, key, anchors)
    pair = pairs(node).find { |name, _| name.is_a?(Psych::Nodes::Scalar) && name.value == key }
    pair && resolve(pair[1], anchors)
  end

  def self.resolve(node, anchors)
    node.is_a?(Psych::Nodes::Alias) ? anchors.fetch(node.anchor) : node
  end

  def self.collect_anchors(node, anchors)
    return if node.nil?

    anchors[node.anchor] = node if !node.is_a?(Psych::Nodes::Alias) && node.respond_to?(:anchor) && node.anchor
    Array(node.children).each { |child| collect_anchors(child, anchors) }
  end
end

if $PROGRAM_NAME == __FILE__
  root = File.expand_path("..", __dir__)
  workflow_dir = ARGV.fetch(0, File.join(root, ".github", "workflows"))
  unless File.directory?(workflow_dir)
    warn "[workflow-shell-checks] Missing workflow directory: #{workflow_dir}"
    exit 2
  end
  workflows = Dir.glob(File.join(workflow_dir, "*.{yml,yaml}")).sort
  findings = []
  run_blocks = 0
  workflows.each do |path|
    report = WorkflowShellChecks.check_file(path)
    findings.concat(report.findings)
    run_blocks += report.run_blocks
  rescue Psych::SyntaxError, KeyError => error
    warn "[workflow-shell-checks] Cannot read #{path}: #{error.message}"
    exit 1
  end
  findings.each do |path, line, kind|
    display = path.start_with?("#{root}/") ? path.delete_prefix("#{root}/") : path
    warn "[workflow-shell-checks] #{display}:#{line}: #{WorkflowShellChecks::REMEDIES.fetch(kind)}"
  end
  exit 1 unless findings.empty?
  if run_blocks.zero?
    warn "[workflow-shell-checks] No bash run block in #{workflow_dir}; the check would be vacuous"
    exit 1
  end
  puts "[workflow-shell-checks] Every [[ ]], (( )) and ! check consumes its status in " \
    "#{run_blocks} bash run blocks of #{workflows.length} workflows"
end
