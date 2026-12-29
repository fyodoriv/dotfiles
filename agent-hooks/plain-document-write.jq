# Recognize text that the shell never runs: note bodies and read-only words.
# This filter consumes shfmt's typed tree, not shell source text.
def quoted_delimiter:
  (.Parts | length) == 1 and
  (.Parts[0] | .Type == "SglQuoted" or
    (.Type == "DblQuoted" and all(.Parts[]; .Type == "Lit")));

def standalone_call:
  select(.Type == "File" and (.Stmts | length) == 1)
  | select(.Stmts[0] | .Background != true and .Coprocess != true and .Negated != true)
  | select(.Stmts[0].Cmd | .Type == "CallExpr" and ((.Assigns // []) | length) == 0);

def plain_word:
  if (.Parts | length) == 1 and .Parts[0].Type == "Lit" then .Parts[0].Value else null end;

def quoted_issue_word:
  quoted_delimiter and .Parts[0].Dollar != true;

def issue_options:
  if length == 0 then []
  elif (.[0] | plain_word | IN("--body", "-b")) and (.[1] | quoted_issue_word) then
    [.[1].Parts[0]] + (.[2:] | issue_options)
  elif (.[0].Parts | length) == 2 and .[0].Parts[0].Type == "Lit" and
       .[0].Parts[0].Value == "--body=" and ({Parts: [.[0].Parts[1]]} | quoted_issue_word) then
    [.[0].Parts[1]] + (.[1:] | issue_options)
  elif (.[0] | plain_word | IN("--title", "-t", "--repo", "-R")) and
       (.[1] | (plain_word != null or quoted_issue_word)) then
    .[2:] | issue_options
  else empty
  end;

def issue_body_span:
  standalone_call
  | select(((.Stmts[0].Redirs // []) | length) == 0)
  | .Stmts[0].Cmd.Args
  | select(([.[0:3][] | plain_word]) == ["gh", "issue", "create"])
  | .[3:] | issue_options
  | select(length == 1)
  | [.[0].Pos.Offset, .[0].End.Offset] | @tsv;

def simple_call:
  select(.Background != true and .Coprocess != true and .Negated != true and
    ((.Redirs // []) | length) == 0 and
    .Cmd.Type == "CallExpr" and ((.Cmd.Assigns // []) | length) == 0);

def static_operand:
  ((plain_word // "") | test("^[A-Za-z0-9_./-]+$")) or
  ((.Parts | length) == 1 and .Parts[0].Type == "DblQuoted" and .Parts[0].Dollar != true and
    (.Parts[0].Parts | length == 1 and
      (.[0] | .Type == "ParamExp" and .Short == true and
        (.Param.Value | test("^[A-Za-z_][A-Za-z0-9_]*$")))));

def literal_argument_spans:
  standalone_call | .Stmts[0] | simple_call | .Cmd.Args
  | if (.[0] | plain_word) == "echo" then
      .[1:][] | select(quoted_issue_word)
    elif length == 4 and (.[0] | plain_word) == "printf" and
         (.[1] | quoted_issue_word) and
         (.[1].Parts[0] | (.Value // ([.Parts[].Value] | join(""))) == "%s %s\\n") and
         (.[2] | static_operand) and (.[3] | quoted_issue_word) then
      .[3]
    elif length == 6 and ([.[0:3][] | plain_word] == ["jq", "-n", "--arg"]) and
         (.[3] | plain_word | strings | test("^[A-Za-z_][A-Za-z0-9_]*$")) and
         (.[4] | quoted_issue_word) and
         (.[5].Parts | length == 1 and .[0].Type == "SglQuoted" and .[0].Dollar != true) and
         (.[5].Parts[0].Value == ("$" + (.[3] | plain_word))) then
      .[4]
    else empty
    end
  | [.Pos.Offset, .End.Offset, "argument"];

def quoted_substitution:
  select((.Parts | length) == 1 and .Parts[0].Type == "DblQuoted" and .Parts[0].Dollar != true)
  | .Parts[0].Parts
  | select(length == 1 and .[0].Type == "CmdSubst" and .[0].Backquotes != true)
  | .[0].Stmts
  | select(length == 1)
  | .[0];

def repo_branch_query:
  quoted_substitution | simple_call | .Cmd.Args
  | select(length == 5 and
      (.[0] | plain_word) == "git" and (.[1] | plain_word) == "-C" and
      (.[2] | static_operand) and
      (.[3] | plain_word) == "branch" and (.[4] | plain_word) == "--show-current");

def repo_branch_comparison_spans:
  select(.Type == "File")
  | select(all(.. | objects | select(.Type == "FuncDecl"); false))
  | select(all(.. | objects | select(.Type == "CallExpr" and ((.Args // []) | length) > 0);
      (.Args[0] | plain_word) as $name | $name != null and
      ($name | IN("alias", "unalias", "eval", "source", ".", "builtin", "enable", "hash") | not)))
  | .Stmts[] | simple_call
  | select(.Cmd.Args | length == 5 and
      (.[0] | plain_word) == "[" and (.[2] | plain_word) == "=" and
      (.[3] | plain_word | strings | test("^[A-Za-z0-9][A-Za-z0-9._/-]*$")) and
      (.[4] | plain_word) == "]" and
      ((.[1] | repo_branch_query) != null))
  | [.Pos.Offset, .Cmd.Args[-1].End.Offset, "comparison"];

# Remove only the words of an exact query. Keep every other substitution,
# including ones in the same quoted argument, in the guard's input.
def current_branch_spans:
  (.Stmts[], (.. | objects | select(.Type == "CallExpr")
    | .Args | select((.[0] | plain_word) | IN("echo", "printf", "gh"))
    | .[1:][] | .Parts[] | select(.Type == "DblQuoted" and .Dollar != true)
    | .Parts[]? | select(.Type == "CmdSubst" and .Backquotes != true)
    | .Stmts | select(length == 1) | .[0]))
  | simple_call | .Cmd.Args
  | select([.[] | plain_word] == ["git", "branch", "--show-current"])
  | [.[0].Pos.Offset, .[-1].End.Offset, "argument"];

# A single cat writing a named note under a quoted directory variable.
# An expanding delimiter is safe only when the entire body is literal.
def directory_note_span:
  standalone_call | .Stmts[0]
  | select([.Cmd.Args[] | plain_word] == ["cat"])
  | .Redirs | select(length == 2 and all(.[]; .N == null))
  | select(any(.[]; (.Op == ">" or .Op == ">>") and
      (.Word.Parts | length == 1 and .[0].Type == "DblQuoted" and .[0].Dollar != true and
        (.[0].Parts | length == 2 and .[0].Type == "ParamExp" and .[0].Short and
          (.[0].Param.Value | test("^[a-zA-Z_][a-zA-Z0-9_]*$")) and
          .[1].Type == "Lit" and (.[1].Value | test("^/[a-zA-Z0-9_.-]+\\.(txt|md)\\z"))))))
  | .[] | select(.Op == "<<" and .Hdoc != null and
      ((.Word | quoted_issue_word) or (.Word | plain_word) != null) and
      all(.Hdoc.Parts[]; .Type == "Lit"))
  | [.Hdoc.Pos.Offset, .Hdoc.End.Offset, "argument"];

# Only the pattern of a direct search feeding head is data. Never remove a
# pipeline stage or a shell option. Leave the rest for the text check.
def search_pattern_spans:
  select($ARGS.named.search == "yes")
  | select(all(.. | objects; .Type != "FuncDecl" and
      ((.Name.Value? // "") | IN("RIPGREP_CONFIG_PATH", "PATH") | not)))
  | select(all(.. | objects | select(.Type == "CallExpr" and (.Args | length) > 0);
      (.Args[0] | plain_word) as $name | $name != null and
      ($name | IN("alias", "eval", "source", ".", "builtin", "enable", "hash", "export") | not)))
  | .Stmts[] | select(.Cmd.Type == "BinaryCmd" and .Cmd.Op == "|")
  | select([.Cmd.Y | simple_call | .Cmd.Args[] | plain_word] as $end
      | $end[0] == "head" and ($end | length) <= 2 and (($end[1] // "-1") | test("^-[0-9]+$")))
  | .Cmd.X | simple_call | .Cmd.Args
  | select((.[0] | plain_word) == "rg" and (.[1] | plain_word) == "-n" and
      (.[2] | quoted_issue_word) and ((.[2].Parts[0].Value // .[2].Parts[0].Parts[0].Value) | startswith("-") | not))
  | select(all(.[3:][]; (plain_word // "" | test("^([a-zA-Z0-9_./][a-zA-Z0-9_./-]*|--glob)$")) or
      (quoted_issue_word and (.Parts[0].Value // "" | test("^![a-zA-Z0-9_./*-]+$")))))
  | [.[2].Pos.Offset, .[2].End.Offset, "argument"];

# Backticks in a quoted document can look like a command followed by a
# flag from another line. Keep any document with a possible destructive
# option or computed argument, even if cat writes it to an ordinary file.
def prose_spans:
  .Stmts[] | select(.Cmd.Type == "CallExpr" and [.Cmd.Args[]? | plain_word] == ["cat"])
  | .Redirs | select(length == 2 and any(.[]; .Op == ">" or .Op == ">>"))
  | .[] | select(.Op == "<<" and (.Word | quoted_issue_word) and .Hdoc != null and
      all(.Hdoc.Parts[]; .Type == "Lit"))
  | ([.Hdoc.Parts[].Value] | join("") | gsub("[\\\\\"']"; "")) as $text
  | select($text | contains("branch"))
  | select($text | test("(?<![A-Za-z0-9_-])-[a-zA-Z]*[DfM]|--(forc|del)|update-ref|refs/") | not)
  | select($text | test("branch[^\\n]*[$]|branch[[:space:]]+\u0060|git[[:space:]]+push"; "i") | not)
  | [.Hdoc.Pos.Offset, .Hdoc.End.Offset, "argument"];

# A literal namespace fixes the target even when a loop supplies the
# suffix. Remove just the subcommand. Nested calls still need inspection.
def other_ref_spans:
  [.Stmts[] | select(.Cmd.Type == "CallExpr" and (.Cmd.Args | length) == 0)
    | .Cmd.Assigns[]? | select(.Append != true and .Index == null and
        (.Value | plain_word // "" | test("^/[A-Za-z0-9_./-]+$")))] as $dirs
  | .. | objects | select(.Type == "CallExpr" and (.Args[0] | plain_word) == "git")
  | .Pos.Offset as $start
  | .Args
  | if (.[1] | plain_word) == "-C" and
       ((.[2] | static_operand) or (.[2].Parts | .[0].Type == "ParamExp" and .[0].Short and
         (.[0].Param.Value | IN($dirs[] | select(.End.Offset < $start) | .Name.Value)) and
         all(.[1:][]; .Type == "Lit" and (.Value | test("^/[A-Za-z0-9_./-]+$")))))
    then .[3:] else .[1:] end
  | select((.[0] | plain_word) == "update-ref" and length == 3)
  | select((.[2].Parts[0].Value // "") | startswith("-") | not)
  | (if (.[1] | plain_word) == "-d" then .[2] else .[1] end) as $ref
  | select($ref.Parts[0].Type == "Lit" and
      ($ref.Parts[0].Value | test("^refs/(?!(heads|remotes)/)[A-Za-z0-9_.-]+/")) and
      all($ref.Parts[]; .Type == "Lit" or .Type == "ParamExp"))
  | select(all(.[2].Parts[]; .Type == "Lit" or .Type == "ParamExp"))
  | [.[0].Pos.Offset, .[0].End.Offset, "argument"];

# Note bodies: a here-document with a quoted opener whose reader only keeps
# the text (cat, git commit -F -, gh --body-file -). This is the one owner of
# "which text is a note" for the Git guard. A body is data only when every
# other command in the call is on the closed list below. Anything this file
# does not name keeps the strict reading.
def plain_statement:
  .Background != true and .Coprocess != true and .Negated != true;

def joined($operators):
  if plain_statement and ((.Redirs // []) | length) == 0 and
     .Cmd.Type == "BinaryCmd" and (.Cmd.Op | IN($operators[]))
  then (.Cmd.X, .Cmd.Y) | joined($operators)
  else .
  end;

# The text of a word the shell takes as written: one part, no expansion, and
# no backslash, glob or brace. Null for every other word.
def literal_word:
  (.Parts // []) as $parts
  | if ($parts | length) != 1 then null
    else $parts[0]
      | if .Type == "Lit" then .Value
        elif .Type == "SglQuoted" and .Dollar != true then .Value
        elif .Type == "DblQuoted" and .Dollar != true and ((.Parts // []) | length) <= 1 and
             all((.Parts // [])[]; .Type == "Lit") then (.Parts[0].Value // "")
        else null
        end
      | if . == null or test("[\\\\*?\\[{]") then null else . end
    end;

def literal_words:
  [.Cmd.Args[]? | literal_word]
  | select(length > 0 and all(.[]; . != null));

# 2>&1, or /dev/null on either side: no file is written.
def quiet_redirect:
  (.Word | literal_word) as $target
  | (.Op == ">&" and ($target | IN("1", "2"))) or
    ((.Op | IN(">", ">>", "<", "&>")) and $target == "/dev/null");

def commit_options:
  if length == 0 then true
  elif (.[0] | IN("-m", "--message", "-F", "--file")) then
    length > 1 and (.[2:] | commit_options)
  else (.[0] | IN("-q", "--quiet", "-a", "--amend", "--no-edit", "-s", "--signoff", "--file=-")) and
    (.[1:] | commit_options)
  end;

def git_call:
  (if .[1] == "-C" then .[3:] else .[1:] end) as $call
  | ($call[1:]) as $rest
  | if ($call[0] | IN("status", "add")) then true
    elif $call[0] == "commit" then ($rest | commit_options)
    elif ($call[0] | IN("log", "diff", "show")) then
      all($rest[]; (startswith("-") | not) or
        test("^(-[0-9]+|--oneline|--stat|--name-only|--name-status|--cached|--staged|--short|--format=.*|--pretty=.*)$"))
    elif $call[0] == "push" then
      all($rest[]; test("^(-u|--set-upstream|-q|--quiet|[A-Za-z0-9_][A-Za-z0-9_./-]*)$"))
    else false
    end;

# The closed list: what may stand beside a note.
def listed_words:
  .[0] as $command
  | if ($command | IN("cat", "head", "tail", "wc", "grep", "ls", "diff", "jq", "echo", "true", "pwd", "cd")) then true
    elif $command == "printf" then all(.[1:][]; startswith("-v") | not)
    elif $command == "git" then git_call
    elif $command == "gh" then
      (.[1] == "pr" and .[2] == "review") or
      ((.[1] | IN("pr", "issue")) and (.[2] | IN("view", "checks", "create", "comment", "edit")))
    elif $command == "orca" then .[1] == "agent" and .[2] == "send"
    elif ($command | IN("python3", "python")) then
      # A note is .md, .txt or .json, so a .py script is never the note.
      (.[1] // "" | test("^[A-Za-z0-9_./~][A-Za-z0-9_./~-]*\\.py$"))
    elif $command == "timeout" then
      (.[1] // "" | test("^[0-9]+[smh]?$")) and length > 2 and (.[2:] | listed_words)
    else false
    end;

def listed_statement:
  plain_statement and .Cmd.Type == "CallExpr" and ((.Cmd.Assigns // []) | length) == 0 and
  all((.Redirs // [])[]; quiet_redirect) and
  ([literal_words | listed_words] == [true]);

def reads_stdin_as_message:
  . as $w
  | if $w[0] == "git" then
      (if $w[1] == "-C" then $w[3:] else $w[1:] end) as $call
      | $call[0] == "commit" and ($call[1:] | commit_options) and
        any(range(1; $call | length);
          (($call[.] | IN("-F", "--file")) and $call[. + 1] == "-") or $call[.] == "--file=-")
    else
      $w[0] == "gh" and ($w[1] | IN("issue", "pr")) and
      ($w[2] | IN("create", "comment", "edit", "review")) and
      any(range(3; $w | length);
        (($w[.] | IN("-F", "--body-file")) and $w[. + 1] == "-") or $w[.] == "--body-file=-")
    end;

def direct_note:
  select(plain_statement)
  | select(.Cmd.Type == "CallExpr" and ((.Cmd.Assigns // []) | length) == 0)
  | (.Redirs // []) as $redirects
  | [$redirects[] | select(.Hdoc != null)] as $heredocs
  | [$redirects[] | select(.Hdoc == null)] as $others
  | select(($heredocs | length) >= 1 and all($heredocs[];
      .N == null and (.Op == "<<" or .Op == "<<-") and
      (.Word | quoted_delimiter) and all(.Hdoc.Parts[]; .Type == "Lit")))
  | literal_words as $words
  | if (($words | length) == 1 and ($words[0] | IN("cat", "/bin/cat", "/usr/bin/cat"))) then
      select(($others | length) <= 1 and
        all($others[]; .N == null and (.Op == ">" or .Op == ">>")))
      | (if $others == [] then "" else
          $others[0].Word | literal_word | strings | select(test("^[A-Za-z0-9_./-]+\\.(md|txt|json)\\z"))
        end) as $path
      | {destination: $path, heredocs: $heredocs}
    else
      select(($words | reads_stdin_as_message) and all($others[]; quiet_redirect))
      | {destination: "", heredocs: $heredocs}
    end;

# Only a message argument may receive the output of a single quoted cat.
# In particular, a shell can run that same output as code.
def message_note:
  simple_call | .Cmd.Args
  | [.[0:-1][] | literal_word] as $prefix
  | select(all($prefix[]; . != null))
  | select(($prefix[:3] == ["orca", "agent", "send"] and ($prefix | length) == 4) or
      ($prefix[:3] == ["gh", "pr", "review"] and ($prefix[-1] | IN("--body", "-b"))))
  | .[-1] | quoted_substitution
  | select(.Cmd.Args[0] | literal_word | IN("cat", "/bin/cat", "/usr/bin/cat"))
  | direct_note | select(.destination == "");

def note_statement:
  direct_note, message_note;

# A note written to disk must not become code in the same call. Beside another
# command, a .json file can be a Git hook tool's command list, and a cd would
# move a relative path away from the folder the hook checks for symlinks.
def safe_destinations($files; $alone):
  ($alone or all($files[]; test("\\.(md|txt)$"))) and
  (all($files[]; startswith("/")) or
    all(.. | objects | select(.Type? == "CallExpr") | .Args[]? | literal_word; . != "cd"));

# Byte spans of every note body, and the files the notes are written to.
def note_bodies:
  select(.Type == "File")
  | [.Stmts[] | joined(["&&", "||"])] as $items
  | select(all($items[];
      ([note_statement] | length) == 1 or all(joined(["&&", "||", "|", "|&"]); listed_statement)))
  | [$items[] | note_statement] as $notes
  | select($notes | length > 0)
  | [$notes[].destination | select(. != "")] as $files
  | select(safe_destinations($files; ($items | length) == 1))
  | {destinations: $files,
     spans: [$notes[].heredocs[].Hdoc
       | [.Pos.Offset, .Pos.Offset + ([.Parts[].Value | utf8bytelength] | add // 0)]]
       | sort_by(.[0]) | reverse};

# #1553: one loop that only prints each folder's branch. This is a closed list
# of shapes: anything not named here keeps the strict reading. The hook first
# refuses every character the shape does not need, so no redirect, &, !,
# assignment, brace, bracket, backquote or comment reaches this filter.
def bare_args:
  .Cmd | select(.Type == "CallExpr") | .Args // [];

def path_text:
  plain_word | strings | select(contains("**") | not);

def loop_value($name):
  .Type == "ParamExp" and .Param.Value == $name;

# $d or "$d", with nothing joined to it.
def folder_word($name):
  (.Parts // [])
  | if length == 1 and .[0].Type == "DblQuoted" and .[0].Dollar != true
    then .[0].Parts // [] else . end
  | length == 1 and (.[0] | loop_value($name));

def folder_git($name):
  (.[0] | plain_word) == "git" and (.[1] | plain_word) == "-C" and
  (.[2] | folder_word($name)) and
  ([.[3:][] | plain_word] |
    . == ["branch", "--show-current"] or . == ["status", "--porcelain"]);

def folder_query($name):
  if .Cmd.Type == "BinaryCmd" and .Cmd.Op == "|"
  then ([.Cmd.X | bare_args | folder_git($name)] == [true]) and
    ([.Cmd.Y | bare_args | [.[] | plain_word]] == [["wc", "-l"]])
  else [bare_args | folder_git($name)] == [true]
  end;

def printed_word($name):
  (.Parts // [])
  | length == 1 and (.[0] | .Type == "DblQuoted" and .Dollar != true and
      all((.Parts // [])[];
        (.Type == "Lit" and (.Value | contains("_") | not)) or loop_value($name) or
        (.Type == "CmdSubst" and ((.Stmts // []) | length) == 1 and
          (.Stmts[0] | folder_query($name)))));

# The loop's words, or nothing when the loop has another shape.
def folder_loop_words:
  .Cmd
  | select(.Type == "ForClause" and .Select != true)
  | .Loop.Name.Value as $name
  | select($name | test("^([a-z]|dir|repo|wt)$"))
  | [.Loop.Items[]? | path_text] as $words
  | select(($words | length) == ((.Loop.Items // []) | length))
  | select(all(.Do[]?;
      [bare_args | select((.[0] | plain_word) == "echo")
        | all(.[1:][]; printed_word($name))] == [true]))
  | $words;

def listing_statement:
  [bare_args | select((.[0] | plain_word) == "ls")
    | all(.[1:][]; [path_text] | length == 1)] == [true];

# Every loop word of a call made only of listings and such loops.
def print_loop_words:
  select(all(.Stmts[]; listing_statement or ([folder_loop_words] | length) == 1))
  | .Stmts[] | folder_loop_words | .[];

# A literal loop item appended to a fixed path stays one word. Accept
# only a direct assignment followed by a directory test and a print.
# Do not remove the loop or any other word from the command.
def assigned_folder_spans:
  select(all(.. | objects; .Type != "FuncDecl" and (.Name.Value? // "") != "IFS"))
  | .Stmts[].Cmd | select(.Type == "ForClause" and .Loop.Type == "WordIter" and
      .Select != true and (.Do | length) == 2 and (.Loop.Items | length) > 0)
  | .Loop.Name.Value as $key
  | select(($key | test("^[a-z][a-z0-9_]*$")) and
      all(.Loop.Items[]; plain_word // "" | test("^[A-Za-z0-9_.-]+$")))
  | .Do[0].Cmd as $set
  | select($set.Type == "CallExpr" and ($set.Args | length) == 0 and ($set.Assigns | length) == 1)
  | $set.Assigns[0] as $assign | $assign.Name.Value as $dir
  | select($assign.Append != true and $assign.Index == null and
      ($dir | test("^[a-z][a-z0-9_]*$")) and ($assign.Value.Parts | length == 2 and
        .[0].Type == "Lit" and (.[0].Value | test("^[A-Za-z0-9_./-]+/$")) and
        .[1].Short and (.[1] | loop_value($key))))
  | .Do[1].Cmd | select(.Type == "BinaryCmd" and .Op == "&&")
  | select([.X | simple_call | .Cmd.Args | length == 4 and
      ([.[] | plain_word] == ["[", "-d", null, "]"]) and (.[2] | folder_word($dir))] == [true])
  | .Y | simple_call | .Cmd.Args | select((.[0] | plain_word) == "echo")
  | .[1:][] | .Parts[] | select(.Type == "DblQuoted" and .Dollar != true)
  | .Parts[]? | select(.Type == "CmdSubst" and .Backquotes != true and (.Stmts | length) == 1)
  | .Stmts[0] | simple_call | .Cmd.Args
  | select(folder_git($dir) and (.[3] | plain_word) == "branch" and .[2].Parts[0].Short)
  | [.[0].Pos.Offset, .[-1].End.Offset, "argument"];

def inert_branch_spans:
  [literal_argument_spans, repo_branch_comparison_spans,
   current_branch_spans, directory_note_span, search_pattern_spans,
   prose_spans, other_ref_spans, assigned_folder_spans]
  | unique
  | sort_by(.[0]) | reverse | .[] | @tsv;

if $ARGS.named.mode == "issue-body" then issue_body_span
elif $ARGS.named.mode == "branch-inert" then inert_branch_spans
elif $ARGS.named.mode == "print-loop" then print_loop_words
else note_bodies end
