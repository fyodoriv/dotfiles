# Recognize text that the shell never runs: note bodies and read-only words.
# This filter consumes shfmt's typed tree, not shell source text.
def quoted_delimiter:
  (.Parts | length) == 1 and
  (.Parts[0] | .Type == "SglQuoted" or
    (.Type == "DblQuoted" and all(.Parts[]; .Type == "Lit")));
def output_path:
  (.Parts | length) == 1 and .Parts[0].Type == "Lit" and
  (.Parts[0].Value | test("^[A-Za-z0-9_./-]+\\.(md|txt|json)$"));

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

def literal_argument_spans:
  standalone_call | .Stmts[0] | simple_call | .Cmd.Args
  | if (.[0] | plain_word) == "echo" then
      .[1:][] | select(quoted_issue_word)
    elif length == 6 and ([.[0:3][] | plain_word] == ["jq", "-n", "--arg"]) and
         (.[3] | plain_word | strings | test("^[A-Za-z_][A-Za-z0-9_]*$")) and
         (.[4] | quoted_issue_word) and
         (.[5].Parts | length == 1 and .[0].Type == "SglQuoted" and .[0].Dollar != true) and
         (.[5].Parts[0].Value == ("$" + (.[3] | plain_word))) then
      .[4]
    else empty
    end
  | [.Pos.Offset, .End.Offset, "argument"];

def static_repo_operand:
  ((plain_word // "") | test("^[A-Za-z0-9_./-]+$")) or
  ((.Parts | length) == 1 and .Parts[0].Type == "DblQuoted" and .Parts[0].Dollar != true and
    (.Parts[0].Parts | length == 1 and
      (.[0] | .Type == "ParamExp" and .Short == true and
        (.Param.Value | test("^[A-Za-z_][A-Za-z0-9_]*$")))));

def repo_branch_query:
  select((.Parts | length) == 1 and .Parts[0].Type == "DblQuoted" and .Parts[0].Dollar != true)
  | .Parts[0].Parts
  | select(length == 1 and .[0].Type == "CmdSubst" and .[0].Backquotes != true)
  | .[0].Stmts
  | select(length == 1)
  | .[0] | simple_call | .Cmd.Args
  | select(length == 5 and
      (.[0] | plain_word) == "git" and (.[1] | plain_word) == "-C" and
      (.[2] | static_repo_operand) and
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

def loop_variables:
  [.. | objects | select(.Type? == "ForClause") | .Loop
    | select(.Type == "WordIter" and
        all((.Items // [])[]; all(.Parts[]; .Type == "Lit")))
    | .Name.Value] as $names
  | [.. | objects | select(.Type? == "CallExpr")
      | ((.Assigns // [])[] | .Name.Value), ((.Args // [])[] | plain_word)] as $written
  | $names - $written;

# "$(git -C <repo> branch --show-current)" inside an echo word only prints a
# name. An unquoted $var is safe only when a for loop sets it from bare words.
def echoed_branch_query_spans:
  select(.Type == "File")
  | select(all(.. | objects | select(.Type? == "FuncDecl"); false))
  | loop_variables as $loop
  | .. | objects | select(.Type? == "CallExpr" and ((.Args // []) | length) > 1)
  | select((.Args[0] | plain_word) == "echo")
  | .Args[1:][] | .Parts[] | select(.Type == "DblQuoted") | .Parts[]
  | select(.Type == "CmdSubst" and .Backquotes != true and (.Stmts | length) == 1)
  | . as $substitution
  | .Stmts[0] | simple_call | .Cmd.Args
  | select(length == 5 and
      (.[0] | plain_word) == "git" and (.[1] | plain_word) == "-C" and
      (.[3] | plain_word) == "branch" and (.[4] | plain_word) == "--show-current" and
      (.[2] | static_repo_operand or
        ((.Parts | length) == 1 and .Parts[0].Type == "ParamExp" and .Parts[0].Short == true and
          (.Parts[0].Param.Value | IN($loop[])))))
  | [$substitution.Pos.Offset, $substitution.End.Offset, "query"];

def inert_branch_spans:
  [literal_argument_spans, repo_branch_comparison_spans, echoed_branch_query_spans]
  | sort_by(.[0]) | reverse | .[] | @tsv;

# Note bodies: a here-document with a quoted opener whose reader only keeps
# the text (cat, git commit -F -, gh --body-file -). This is the one owner of
# "which text is a note" for the Git guard.
def chained:
  if .Cmd.Type == "BinaryCmd" and (.Cmd.Op | IN("&&", "||"))
  then (.Cmd.X, .Cmd.Y) | chained
  else .
  end;

def reads_stdin_as_message:
  [.[] | plain_word] as $w
  | (($w[0:2] == ["git", "commit"]) and
      ([range(2; $w | length) | select(($w[.] | IN("-F", "--file")) and $w[. + 1] == "-")
        , select($w[.] == "--file=-")] | length) > 0)
    or
    (($w[0] == "gh") and ($w[1] | IN("issue", "pr")) and
      ($w[2] | IN("create", "comment", "edit", "review")) and
      ([range(3; $w | length) | select(($w[.] | IN("-F", "--body-file")) and $w[. + 1] == "-")
        , select($w[.] == "--body-file=-")] | length) > 0);

def note_statement:
  select(.Background != true and .Coprocess != true and .Negated != true)
  | select(.Cmd.Type == "CallExpr" and ((.Cmd.Assigns // []) | length) == 0)
  | (.Redirs // []) as $redirects
  | [$redirects[] | select(.Hdoc != null)] as $heredocs
  | [$redirects[] | select(.Op == ">" or .Op == ">>")] as $outputs
  | select(($heredocs | length) >= 1 and all($heredocs[];
      .N == null and (.Op == "<<" or .Op == "<<-") and
      (.Word | quoted_delimiter) and all(.Hdoc.Parts[]; .Type == "Lit")))
  | .Cmd.Args as $args
  | if (($args | length) == 1 and ($args[0] | plain_word | IN("cat", "/bin/cat", "/usr/bin/cat"))) then
      select(($outputs | length) <= 1 and
        ($redirects | length) == (($heredocs | length) + ($outputs | length)) and
        all($outputs[]; .N == null and (.Word | output_path)))
      | {destination: ($outputs[0].Word.Parts[0].Value // ""), heredocs: $heredocs}
    else
      select($args | reads_stdin_as_message)
      | {destination: "", heredocs: $heredocs}
    end;

def base_name: split("/") | last // "";
def word_text: [.. | objects | .Value? | strings] | join("");
def mentions($name): any(.. | objects | .Value? | strings; contains($name));

# A call may name the note file only when it reads it as data.
def reads_as_data($name):
  [(.Args // [])[] | word_text] as $w
  | ($w[0] | base_name) as $command
  | if ($command | IN("cat", "head", "tail", "wc", "grep", "ls", "diff", "rm")) then true
    elif $command == "git" then all($w[]; . != "config" and . != "-c")
    elif $command == "gh" then all($w[]; . != "alias")
    elif ($command | test("^(python[0-9.]*|perl|ruby|node)$")) then
      (($w | length) > 1) and ($w[1] | startswith("-") or contains($name) | not)
    else false
    end;

# True when some other command could run a note: a shell, a rewritten command
# word, a function, or the note file named where its text may become code.
def can_run_notes($names):
  any(.. | objects | select(.Type? == "FuncDecl"); true)
  or any(.. | objects | select(.Type? == "CallExpr" and ((.Args // []) | length) > 0);
      (.Args[0] | plain_word) == null
      or (.Args[0] | word_text | IN(".", "source", "alias", "exec", "trap"))
      or any(.Args[] | word_text | base_name;
          IN("bash", "sh", "zsh", "dash", "ksh", "fish", "csh", "tcsh", "eval", "source", "xargs", "parallel")))
  or (. as $tree
      | any($names[]; . as $name
          | any($tree | .. | objects | select(.Type? == "CallExpr" and ((.Args // []) | length) > 0);
              mentions($name) and (reads_as_data($name) | not))
            or any($tree | .. | objects | select(.Op? == "<" or .Op? == "<<<") | .Word;
                 mentions($name))
            or any($tree | .. | objects | select(.Type? == "CmdSubst" or .Type? == "ProcSubst");
                 mentions($name))
            or any($tree | .. | objects | select(.Type? == "BinaryCmd" and (.Op == "|" or .Op == "|&"));
                 mentions($name) and
                 any(.. | objects | select(.Type? == "CallExpr" and ((.Args // []) | length) > 0);
                   reads_as_data($name) | not))));

# Byte spans of every note body, and the files the notes are written to.
def note_bodies:
  select(.Type == "File")
  | . as $tree
  | [.Stmts[] | chained | note_statement]
  | select(length > 0)
  | . as $notes
  | [$notes[].destination | select(. != "")] as $files
  | select(($tree | del(.. | objects | .Hdoc?) | can_run_notes([$files[] | base_name])) | not)
  | {destinations: $files,
     spans: [$notes[].heredocs[].Hdoc
       | [.Pos.Offset, .Pos.Offset + ([.Parts[].Value | utf8bytelength] | add // 0)]]
       | sort_by(.[0]) | reverse};

if $ARGS.named.mode == "issue-body" then issue_body_span
elif $ARGS.named.mode == "branch-inert" then inert_branch_spans
else note_bodies end
