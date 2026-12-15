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
# status when `&&` or `||` follows it, or as the last command of an
# if/elif/while/until condition:
#
#   [[ … ]] || { echo "::error::<what failed>"; exit 1; }
#
# One rule covers every bash run block, also its last command and jobs on
# Linux runners, so a check keeps failing its step when a line is appended
# after it or its job moves to another runner. A check that ends a `{ }`
# group, a subshell or a compound body is rejected even when that compound's
# own status is consumed; put the `||` on the check itself. A check piped
# into another command is rejected even when the pipeline's status is
# consumed: without pipefail that status is the last command's. A pipeline
# that a check ends stops the step like any failed pipeline. In a condition,
# a check that another command follows before `then` or `do` decides nothing.
#
# The scan splits the script the way bash does: quoted strings, expansions,
# comments, here-document bodies, redirection targets, array literals, extglob
# patterns, loop headers and case patterns are not commands, and `[[` starts a
# check only where a command starts. A redirection alone is a command. Text
# inside `$( )`, `<( )`, backquotes, or strings passed to `eval` or `bash -c`
# is not scanned. A command or process substitution ends where bash 4 and
# later end it, past the quotes, comments, here-documents and case patterns
# inside it. Bash 3.2 counts parentheses and quotes inside a substitution
# instead, so it misreads a case pattern without its opening parenthesis, or
# an unmatched parenthesis or quote in a here-document, there. Quotes inside
# `${ }` quote as Bash 3.2 reads them, also within double quotes and in POSIX
# mode. Bash 5.2 in POSIX mode reads a single quote inside a double-quoted
# `${ }` literally; the scan does not model that, because Bash 3.2.57 rejects
# such a quote in every mode (`set -o posix`, `--posix`, `POSIXLY_CORRECT`,
# `sh`), so a script that needs it cannot run on the macOS runners.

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

  # `offset` is where the token starts in the scanned text.
  Token = Struct.new(:kind, :text, :line, :offset)

  # Splits a script into words, operators, newlines, redirections (each with
  # its target), `[[ … ]]` and `(( … ))` commands. A here-document body is
  # skipped after the newline that ends the line of its operator.
  class Lexer
    OPERATORS = [";;&", ";;", ";&", ";", "&&", "||", "|&", "|", "&", "(", ")"].freeze
    REDIRECTIONS = ["<<<", "<<-", "<<", "<&", "<>", "<", ">>", ">&", ">|", ">", "&>>", "&>"].freeze
    METACHARACTERS = " \t\n;&|()<>"
    ASSIGNMENT_PREFIX = /\A[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\+?=\z/.freeze
    CASE_TERMINATORS = [";;", ";&", ";;&"].freeze
    # Reserved words that a command follows.
    COMMAND_PREFIXES = %w[! do elif else if then time until while].freeze
    ANSI_C_ESCAPES = {
      "a" => "\a", "b" => "\b", "e" => "\e", "E" => "\e", "f" => "\f", "n" => "\n", "r" => "\r",
      "t" => "\t", "v" => "\v", "\\" => "\\", "'" => "'", '"' => '"', "?" => "?",
    }.freeze
    HEX_ESCAPE_WIDTHS = { "x" => 2, "u" => 4, "U" => 8 }.freeze

    def initialize(text)
      @text = text
      @index = 0
      @line = 1
      @heredocs = []
      @tokens = []
      @command_start = true
    end

    def tokens
      read_token while @index < @text.length
      @tokens
    end

    private

    # Reads one token, or skips blanks or a comment.
    def read_token
      skip_blanks
      return if @index >= @text.length

      start = @index
      line = @line
      if @text[@index] == "\n"
        advance
        emit(:newline, start, line)
        skip_heredoc_bodies
      elsif @text[@index] == "#"
        advance while @index < @text.length && @text[@index] != "\n"
      elsif at?("<(") || at?(">(")
        scan_word
      elsif (redirection = redirection_at)
        scan_redirection(*redirection)
      elsif at?("((")
        skip_balanced("(", ")")
        emit(:arith, start, line)
      elsif (operator = OPERATORS.find { |candidate| at?(candidate) })
        advance(operator.length)
        emit(:op, start, line)
      elsif at?("[[") && blank_or_end?(@index + 2) && @command_start
        scan_double_bracket
      else
        scan_word
      end
    end

    def emit(kind, start, line)
      token = Token.new(kind, @text[start...@index], line, start)
      @command_start = command_start_after?(token)
      @tokens << token
    end

    # Whether a command, and so a `[[ ]]` check, can start after the token:
    # after an operator or a newline, and after a word that a command can
    # follow (`!`, `if`, `then`, `time -p`, `{` …), also where the word is
    # not at a command start itself: `do` may follow a loop header, and
    # `then` a `}`. After any other word, a redirection or a check, `[[` is
    # an argument or a command name.
    def command_start_after?(token)
      case token.kind
      when :op, :newline then true
      when :word
        COMMAND_PREFIXES.include?(token.text) || token.text == "{" ||
          (token.text == "-p" && @tokens.last&.text == "time")
      else false
      end
    end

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
        delimiter, strip_tabs, quoted = @heredocs.shift
        while @index < @text.length
          body_line = read_body_line(continued: !quoted)
          body_line = body_line.sub(/\A\t+/, "") if strip_tabs
          break if body_line.b == delimiter
        end
      end
    end

    # Reads the next line of a here-document body. When its delimiter is not
    # quoted, a line that ends in an unescaped backslash goes on with the
    # next one, also to make the delimiter line.
    def read_body_line(continued:)
      body_line = +""
      loop do
        line_end = @text.index("\n", @index) || @text.length
        physical = @text[@index...line_end]
        advance(line_end - @index + 1)
        return body_line << physical unless continued && line_end < @text.length && physical[/\\*\z/].length.odd?

        body_line << physical.chop
      end
    end

    # The file descriptor digits and the operator of a redirection that starts
    # here, or nil.
    def redirection_at
      digits_end = @index
      digits_end += 1 while digits_end < @text.length && @text[digits_end].match?(/\d/)
      operator = REDIRECTIONS.find { |candidate| @text[digits_end, candidate.length] == candidate }
      operator && [@text[@index...digits_end], operator]
    end

    # A redirection becomes one token with its file descriptor and target, so
    # neither is read as a command. `<<` and `<<-` register the here-document
    # they open.
    def scan_redirection(digits, operator)
      line = @line
      start = @index
      advance(digits.length + operator.length)
      advance while @index < @text.length && " \t".include?(@text[@index])
      target = read_word
      if ["<<", "<<-"].include?(operator)
        delimiter, quoted = heredoc_delimiter(target)
        @heredocs << [delimiter, operator == "<<-", quoted]
      end
      emit(:redirection, start, line)
    end

    # The line that ends a here-document, as bytes: its word after quote
    # removal, and whether any of the word was quoted. Quotes are removed,
    # not what they quote; a `$'…'` string decodes its escapes.
    def heredoc_delimiter(word)
      delimiter = "".b
      index = 0
      while index < word.length
        character = word[index]
        if character == "\\"
          delimiter << word[index + 1].to_s.b
          index += 2
        elsif word[index, 2] == "$'"
          text, index = ansi_c_string(word, index + 2)
          delimiter << text
        elsif character == "'"
          index += 1
          while index < word.length && word[index] != "'"
            delimiter << word[index].b
            index += 1
          end
          index += 1
        elsif character == '"' || word[index, 2] == '$"'
          index += character == "$" ? 2 : 1
          while index < word.length && word[index] != '"'
            index += 1 if word[index] == "\\" && "$`\"\\".include?(word[index + 1].to_s)
            delimiter << word[index].to_s.b
            index += 1
          end
          index += 1
        else
          delimiter << character.b
          index += 1
        end
      end
      [delimiter, word.match?(/['"\\]/)]
    end

    # Decodes a `$'…'` string from its first character after `$'`; returns
    # its bytes and the index after its closing quote.
    def ansi_c_string(word, index)
      text = "".b
      while index < word.length && word[index] != "'"
        if word[index] != "\\"
          text << word[index].b
          index += 1
          next
        end
        escape = word[index + 1].to_s
        index += 2
        width = HEX_ESCAPE_WIDTHS[escape]
        digits = width && word[index, width][/\A\h+/]
        if ANSI_C_ESCAPES.key?(escape)
          text << ANSI_C_ESCAPES[escape]
        elsif escape.match?(/\A[0-7]\z/)
          octal = word[index - 1, 3][/\A[0-7]+/]
          text << (octal.to_i(8) & 0xff).chr
          index += octal.length - 1
        elsif digits && (escape == "x" || digits.to_i(16) < 0x110000)
          text << (escape == "x" ? digits.to_i(16).chr : [digits.to_i(16)].pack("U").b)
          index += digits.length
        elsif escape == "c" && index < word.length
          control = word[index]
          text << (control == "?" ? 0x7f : control.upcase.ord & 0x1f).chr
          index += 1
        else
          text << "\\" << escape.b
        end
      end
      [text, index + 1]
    end

    def scan_word
      line = @line
      start = @index
      read_word
      # Every metacharacter has its own branch in #read_token; fail instead of
      # looping if a change breaks that.
      raise "cannot read a shell word at line #{line}" if @index == start

      emit(:word, start, line)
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
          skip_substitution
        elsif character == "(" && (@text[start...@index].match?(ASSIGNMENT_PREFIX) || extglob_open?(start))
          skip_balanced("(", ")")
        elsif METACHARACTERS.include?(character)
          break
        else
          advance
        end
      end
      @text[start...@index]
    end

    # `@(`, `*(`, `+(`, `?(` and `!(` open an extglob pattern inside a word,
    # except a `!` that starts a command: that negates a subshell.
    def extglob_open?(start)
      return false unless @index > start && "@*+?!".include?(@text[@index - 1])

      !(@index - 1 == start && @text[start] == "!" && @command_start)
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
      if at?("$((")
        advance
        skip_balanced("(", ")")
      elsif at?("$(")
        advance
        skip_substitution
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
    # expansions. Bash 3.2 reads single quotes and `$'…'` as quotes inside
    # `${ }` also when it stands in double quotes, in every mode.
    def skip_balanced(open, close)
      depth = 0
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
        else
          depth += 1 if character == open
          depth -= 1 if character == close
          advance
          return if depth.zero?
        end
      end
    end

    # Skips a command or process substitution from its "(" to the ")" that
    # ends it. Its text is read as a script, whose tokens are dropped: a ")"
    # in a comment, a quoted string or a here-document is not its end, and
    # neither is the ")" that ends a case pattern. A here-document whose body
    # is not inside the substitution has none: the lines after it are
    # commands.
    def skip_substitution
      outer_tokens = @tokens
      outer_heredocs = @heredocs
      outer_command_start = @command_start
      @tokens = []
      @heredocs = []
      @command_start = true
      advance
      depth = 0
      cases = []
      while @index < @text.length
        count = @tokens.length
        command_start = @command_start
        read_token
        next if @tokens.length == count

        token = @tokens.last
        case token.kind
        when :op
          if token.text == ")" && cases.last == :pattern
            cases[-1] = :body
          elsif token.text == ")"
            break if depth.zero?

            depth -= 1
          elsif token.text == "("
            depth += 1 unless cases.last == :pattern
          elsif CASE_TERMINATORS.include?(token.text) && cases.last == :body
            cases[-1] = :pattern
          end
        when :word
          if cases.last == :subject
            cases[-1] = :pattern if token.text == "in"
          elsif cases.last == :pattern
            cases.pop if token.text == "esac"
          elsif command_start && token.text == "case"
            cases << :subject
          elsif command_start && token.text == "esac" && cases.last == :body
            cases.pop
          end
        end
      end
    ensure
      @tokens = outer_tokens
      @heredocs = outer_heredocs
      @command_start = outer_command_start
    end

    # `[[ … ]]` ends at a `]]` word. `&&`, `||`, `<`, `>`, parentheses and
    # comments inside it are part of the expression. A word, and so a `]]` or
    # a comment, starts after an unescaped blank or operator character: an
    # escaped character, a quote or an expansion goes on with the word, and a
    # backslash-newline, which bash removes, changes nothing.
    def scan_double_bracket
      line = @line
      start = @index
      advance(2)
      word_start = false
      while @index < @text.length
        character = @text[@index]
        if word_start && at?("]]") && (@index + 2 >= @text.length || METACHARACTERS.include?(@text[@index + 2]))
          advance(2)
          break
        elsif word_start && character == "#"
          advance while @index < @text.length && @text[@index] != "\n"
        elsif character == "\\"
          word_start = false unless @text[@index + 1] == "\n"
          advance(2)
        else
          word_start = METACHARACTERS.include?(character)
          if character == "'"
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
      end
      emit(:dbracket, start, line)
    end
  end

  # `pending` is a check that ended a pipeline of a condition: the end of the
  # condition consumes it, a command that follows it overwrites its status.
  Frame = Struct.new(:kind, :part, :pipeline, :pending)
  # A pipeline being read: the line it starts on, the line and kind of its
  # current command (kind nil until it is known), whether `!` negates it,
  # whether a command is piped into its current one, and the [line, kind] of
  # the check whose status a group or subshell in a condition passes on.
  Pipeline = Struct.new(:line, :command_line, :kind, :negated, :piped, :carried)

  # Follows reserved words only as far as needed to know whether a pipeline
  # stands in a condition, ends with `&&` or `||`, or ends otherwise.
  class Parser
    SEPARATORS = [";", "&"].freeze
    CASE_TERMINATORS = Lexer::CASE_TERMINATORS
    # A newline after one of these continues the command.
    CONTINUATIONS = ["&&", "||", "|", "|&"].freeze
    # Reserved words that may follow a group or subshell without a separator.
    AFTER_COMPOUND = %w[then do else elif fi done esac }].freeze
    CHECKS = %i[dbracket arith].freeze

    attr_reader :findings

    def initialize(tokens)
      @tokens = tokens
      @findings = []
      @frames = [Frame.new(:script, :body, nil, nil)]
      @command_position = true
      @continued = false
      @after_compound = false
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
        if token.kind == :newline
          separator(token) unless @continued
        else
          @continued = false
          after_compound = @after_compound
          @after_compound = false
          case token.kind
          when :op then operator(token)
          when :dbracket, :arith then check_command(token)
          when :redirection then redirection(token)
          when :word then word(token, after_compound)
          end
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
      pipeline = frame.pipeline
      if pipeline.nil?
        overwrite_pending
        frame.pipeline = Pipeline.new(line, line, kind, false, false, nil)
      elsif pipeline.kind.nil?
        pipeline.kind = kind
        pipeline.command_line = line
      end
    end

    # A command after a pending check of a condition decides the condition
    # in its place.
    def overwrite_pending
      @findings << frame.pending if frame.pending
      frame.pending = nil
    end

    # The [line, kind] of the check or `!` whose status is the pipeline's.
    def deciding_check(pipeline)
      return [pipeline.line, :bang] if pipeline.negated
      return [pipeline.command_line, pipeline.kind] if CHECKS.include?(pipeline.kind)

      pipeline.carried
    end

    # Ends the current pipeline of the innermost frame and records the check
    # that decides its status when nothing consumes that status. In a
    # condition, a pipeline that `;` or a newline ends is pending instead.
    def finish(consumed:, async: false)
      pipeline = frame.pipeline
      frame.pipeline = nil
      return if pipeline.nil? || consumed

      check = deciding_check(pipeline)
      return if check.nil?

      if frame.part == :condition && !async
        frame.pending = check
      elsif async || pipeline.negated || !pipeline.piped || !CHECKS.include?(pipeline.kind)
        # A failed pipeline of more than one command stops the step, also
        # when a check ends it.
        @findings << check
      end
    end

    # A command piped into another loses its status unless pipefail is set,
    # whatever consumes the pipeline's status.
    def pipe
      pipeline = frame.pipeline
      if pipeline
        check = CHECKS.include?(pipeline.kind) ? [pipeline.command_line, pipeline.kind] : pipeline.carried
        @findings << check if check
        pipeline.kind = nil
        pipeline.carried = nil
        pipeline.piped = true
      end
      @command_position = true
    end

    def open_frame(kind, part, line)
      start_pipeline(line, :compound)
      @frames << Frame.new(kind, part, nil, nil)
    end

    # The last pipeline of a group or subshell in a condition decides the
    # status of that compound, which the enclosing pipeline carries.
    def close_frame
      carried = nil
      if frame.part == :condition && %i[group subshell].include?(frame.kind)
        carried = frame.pipeline ? deciding_check(frame.pipeline) : frame.pending
        frame.pipeline = nil
        frame.pending = nil
      else
        finish(consumed: false)
      end
      @frames.pop if @frames.length > 1
      frame.pipeline.carried = carried if carried && frame.pipeline
      @command_position = false
      @after_compound = true
    end

    # A group or subshell inside a condition belongs to that condition.
    def nested_part
      frame.part == :condition ? :condition : :body
    end

    def separator(token)
      return if %i[subject pattern].include?(frame.part)

      finish(consumed: false, async: token.text == "&")
      @command_position = true
    end

    def operator(token)
      case token.text
      when *SEPARATORS then separator(token)
      when *CASE_TERMINATORS
        finish(consumed: false)
        frame.part = :pattern if frame.kind == :case
      when "&&", "||"
        finish(consumed: true)
        @command_position = true
      when "|", "|&" then pipe
      when "(" then open_parenthesis(token)
      when ")" then close_parenthesis
      end
      @continued = CONTINUATIONS.include?(token.text)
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

    # A redirection where a command starts begins a simple command, which
    # may be the redirection alone. No reserved word follows it.
    def redirection(token)
      return unless @command_position && %i[body condition].include?(frame.part)

      start_pipeline(token.line, :simple)
      @command_position = false
    end

    def word(token, after_compound)
      case frame.part
      when :subject
        frame.part = :pattern if token.text == "in"
      when :pattern
        close_frame if token.text == "esac"
      else
        @command_position = true if after_compound && AFTER_COMPOUND.include?(token.text)
        reserved_word_or_command(token) if @command_position
      end
    end

    def reserved_word_or_command(token)
      case token.text
      when "!"
        start_pipeline(token.line, nil)
        frame.pipeline.negated = true
      when "time"
        start_pipeline(token.line, nil)
        # `time -p` times the command after its option.
        @index += 1 if @tokens[@index + 1]&.kind == :word && @tokens[@index + 1].text == "-p"
      when "if" then open_frame(:if, :condition, token.line)
      when "while", "until" then open_frame(:loop, :condition, token.line)
      when "for", "select"
        # Words up to `do` are a loop header, not commands. `do` may follow
        # the name or the arithmetic header at once.
        open_frame(:loop, :body, token.line)
        @command_position = false
        header, after = @tokens[@index + 1, 2]
        if %i[word arith].include?(header&.kind) && after&.kind == :word && after.text == "do"
          @index += 2
          @command_position = true
        end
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

    # `then` and `do` end a condition, whose last pipeline decides it.
    def switch_part(kind, part)
      return unless frame.kind == kind

      if frame.part == :condition
        frame.pipeline = nil
        frame.pending = nil
      else
        finish(consumed: false)
      end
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
  # [path, line in the file, kind, note]; a note says where in its run
  # block a check is when the file line cannot.
  def self.check_file(path)
    report = Report.new([], 0)
    bash_run_blocks(path).each do |run|
      report.run_blocks += 1
      scan(run.value).each do |line, kind|
        number, note = file_line(run, line)
        report.findings << [path, number, kind, note]
      end
    end
    report
  end

  # The scalar nodes of the bash run blocks of a workflow file, each once:
  # an anchored block counts where a bash step first uses it.
  def self.bash_run_blocks(path)
    blocks = []
    Psych.parse_stream(File.read(path)).children.each do |document|
      anchors = {}
      collect_anchors(document.root, anchors)
      root = resolve(document.root, anchors)
      workflow_shell = default_shell(root, anchors)
      pairs(value_for(root, "jobs", anchors)).each do |_, job_node|
        job = resolve(job_node, anchors)
        job_shell = default_shell(job, anchors) || workflow_shell
        steps = value_for(job, "steps", anchors)
        next unless steps.is_a?(Psych::Nodes::Sequence)

        steps.children.each do |step_node|
          step = resolve(step_node, anchors)
          run = value_for(step, "run", anchors)
          next unless run.is_a?(Psych::Nodes::Scalar) && bash?(shell_of(step, anchors) || job_shell)

          blocks << run unless blocks.any? { |block| block.equal?(run) }
        end
      end
    end
    blocks
  end

  # The file line of line `line` of a run block's text, and a note when the
  # block folds its lines, so that a line of its text is no line of the file.
  def self.file_line(run, line)
    if run.style == Psych::Nodes::Scalar::LITERAL
      # A literal block's text starts on the line after its indicator.
      [run.start_line + 1 + line, nil]
    elsif run.style != Psych::Nodes::Scalar::FOLDED && run.start_line == run.end_line
      [run.start_line + 1, nil]
    else
      [run.start_line + 1, "line #{line} of the folded text of the run block that starts here"]
    end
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
  findings.each do |path, line, kind, note|
    display = path.start_with?("#{root}/") ? path.delete_prefix("#{root}/") : path
    where = note ? "#{display}:#{line}: #{note}" : "#{display}:#{line}"
    warn "[workflow-shell-checks] #{where}: #{WorkflowShellChecks::REMEDIES.fetch(kind)}"
  end
  exit 1 unless findings.empty?
  if run_blocks.zero?
    warn "[workflow-shell-checks] No bash run block in #{workflow_dir}; the check would be vacuous"
    exit 1
  end
  puts "[workflow-shell-checks] Every [[ ]], (( )) and ! check consumes its status in " \
    "#{run_blocks} bash run blocks of #{workflows.length} workflows"
end
