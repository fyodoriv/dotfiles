# Learn vim with small Python edits

Five minutes a day for a week is enough for everyday edits. This page is for a
person who has never used vim. Nothing here can break your files: lessons open
in a throwaway window.

## Before and after

The same Python file in the vim that macOS ships, first with factory settings,
then with this setup.

![Before: plain text with no line numbers or colors. After: line numbers, colors, a ruff warning beside the line, a changed-line mark and the current mode](images/vim-before-after.svg)

More pictures like this: [before-after.md](before-after.md).

| | Factory vim | With dotfiles |
|---|---|---|
| Learn it | `vimtutor` | `:Practice`, 5 minutes a day, with answers checked |
| Forgot a key | Search the web | `:Keys` |
| See problems | Run a tool by hand | Shown beside the line |
| Run the file | Leave vim, type the command | `F5` |
| Format | Run a tool by hand | On save |
| Undo after you reopen a file | No | Yes |
| Which mode am I in? | `-- INSERT --` only while typing | Always in the status line |

## Start now

1. Open a terminal and type `vim`.
2. Type `:Practice` and press Enter. This opens the next 5-minute lesson.
3. Change each text until it matches its goal.
4. Type `:Check`. It says what is done and what is next.
5. Type `:q` to leave.

Stuck? Press `Esc` twice, then `u` to undo. `:q!` leaves and throws away
changes.

## The week

| Day | You learn | Keys |
|---|---|---|
| 1 | Type, stop, undo | `i` `Esc` `x` `u` |
| 2 | Move fast | `w` `b` `0` `$` `A` `I` |
| 3 | Delete and change | `dw` `dd` `D` `cw` |
| 4 | Copy, paste, repeat | `yy` `p` `3dd` |
| 5 | Change what is inside | `ci"` `ci(` `ciw` `.` |
| 6 | Find and replace | `/` `n` `*` `:s` |
| 7 | A real Python edit | `o` `>>` and your own choice |

- `:Practice` opens the day after the last one you finished.
- `:Practice 3` opens day 3 again.
- `:Keys` shows the cheat sheet. The same text is in
  [keys.txt](../home/vim-practice/keys.txt).
- After day 7, make one real edit in vim each day.
- Want more? Run `vimtutor` in the shell. It is vim's own 30-minute course.

## Edit a Python file

Type `vim hello.py`. Hold `fn` for the F keys on a Mac laptop, or use the
Space keys.

| Key | What it does |
|---|---|
| `F5` or `Space` `r` `r` | Saves and runs the file. It uses the nearest `.venv` when there is one |
| `F6` or `Space` `c` `e` | Lists problems that ruff finds. `Enter` jumps to one, `:cclose` hides the list |
| `F7` or `Space` `c` `f` | Formats the file with ruff |
| `g]` and `g[` | Next and previous problem |
| `gcc` | Turns a line into a comment, and back |

With the plugins installed, saving a Python file also formats it.

`Space` `r` `r` (run), `Space` `c` `f` (format), `jk` to stop typing, `gcc` and
the split keys do the same in JetBrains editors.

## Practice for an interview

You have two vims. Use the full one every day. Use the plain one to practice
for a coding interview in a web editor.

![Every day: full vim with warnings beside the lines and changed-line marks. Practice: interview vim with line numbers, colors and a minutes counter, and nothing else](images/interview-before-after.svg)

| | Full vim | Interview vim |
|---|---|---|
| Open it | `vim file.py` | `vim-interview file.py`, or `:Interview` inside vim |
| Warnings beside the line | Yes | No |
| Format on save | Yes | No |
| Closes brackets for you | Yes | No |
| Autocomplete | `Ctrl-n` | No |
| `jk`, `gcc`, `Space` keys, `F6`, `F7` | Yes | No |
| Line numbers, colors, matching bracket | Yes | Yes |
| `F5` runs the file | Yes | Yes, like the Run button |
| Clock | No | Minutes since you started |

1. Type `vim-interview`. It opens an empty Python file.
2. Solve one problem. Look at the minutes at the bottom.
3. Press `F5` to run it. Press `Esc`, then `:wq` to save and leave.
4. Read your answer later in `~/interview-practice`.

`:Interview %` opens the file you are in. When you leave, you are back in full
vim with your changes.

**In the real interview,** turn vim on in the editor's settings first:

- **CoderPad:** Settings, lower right, then
  [Key bindings](https://coderpad.io/resources/docs/interview/pads/settings).
- **HackerRank:** Settings, upper right, then Editor preferences and
  [Edit mode](https://hackerrank-knowledge-base.help.usepylon.com/articles/6563947154).

Both also have a switch for autocomplete. Practice without it, because you may
not get it. Web editors have no `:q` and no split windows. Save and run with
their buttons.

Interview vim reads none of your own vim files. It works when you
[keep your own vim config](#you-already-have-a-vim-config) too.

## What gets installed

- `~/.vimrc` links to [`home/vimrc`](../home/vimrc). It is linked only when vim
  has factory settings; see [You already have a vim config](#you-already-have-a-vim-config).
- `ruff` comes from Homebrew. Without it, `F6` and `F7` say how to install it.
- Six plugins go to `~/.vim/pack/dotfiles`. Vim works without them.

| Plugin | Why |
|---|---|
| catppuccin/vim | The same light and dark colors as Ghostty |
| lightline.vim | A status line that shows the mode you are in |
| ale | Ruff problems beside the line, and format on save |
| vim-gitgutter | Marks changed lines |
| vim-commentary | `gcc` |
| auto-pairs | Closes brackets and quotes |

Each plugin is fixed to one reviewed commit in the
[plugin script](../.chezmoiscripts/run_after_vim-plugins.sh). Nothing updates
by itself.

## Make it yours

Type `:Settings`. It opens `~/.vimrc.local` with ideas you can turn on. Your
file loads last, so it wins, and dotfiles never changes it.

```vim
let g:ale_fix_on_save = 0      " do not format when I save
let g:AutoPairs = {}           " do not close brackets for me
```

## You already have a vim config

Then dotfiles keeps yours. It looks at `~/.vimrc`, `~/.vim/vimrc`,
`~/.config/vim/vimrc` and `~/.exrc`. A file with only comments counts as
factory settings.

- **Try this one first.** Nothing changes: `vim -u ~/apps/dotfiles/home/vimrc`
- **Switch to it.** Your `~/.vimrc` is saved as `~/.vimrc.before-dotfiles` (a
  second save adds the date). Your other vim files stay where they are, and vim
  skips them until you go back:

  ```bash
  dotfiles config set vim_config dotfiles
  dotfiles apply
  ```

- **Go back.** The file saved last returns:

  ```bash
  dotfiles config set vim_config mine
  dotfiles apply
  ```

- **Use both.** Keep your file and add this as its first line:
  `source ~/apps/dotfiles/home/vimrc`

The plugins come only when you switch. Without them you have the lessons and the
Python keys, but no `gcc`, no warnings beside the line and no format on save.

## Good to know

To paste text from the Mac, press `i` and then `Cmd-V`. To copy to the Mac,
select lines with `V` and press `Space` `y`.

Undo history stays in `~/.vim/undo`, so `u` works after you reopen a file.
These files keep no history: temporary files, `.env` files, `.pem` and `.key`
files, `id_*` keys, and names with `secret` or `credential`.

To remove the plugins, delete `~/.vim/pack/dotfiles`.
