# Before and after

Each picture shows the same task twice on the same Mac: first with macOS
factory settings, then with dotfiles. A script runs both for real and draws
what the terminal showed. The shop files are made up, and both sides use the
same dark colors. tmux is not part of macOS, so its first picture shows tmux's
own defaults.

Want your own settings instead? Each part below names its file.
[what-gets-changed.md](what-gets-changed.md) lists every file dotfiles
touches, and `~/.zshrc.local` holds your own shell lines.

## The prompt

![Before: only the folder name. After: the folder path, the git branch, one changed file, one new file, the Python version, and a gray suggestion that finishes the command](images/prompt-before-after.svg)

- You see the branch and what changed without asking git.
- Gray text finishes the command from your history. Press the right arrow to accept it.
- Set in [starship.toml](../dot_config/starship.toml) and [zshrc](../home/zshrc).

## See what changed

![Before: removed and added lines in one column. After: old and new code side by side, with line numbers and the changed words marked](images/diff-before-after.svg)

- Old code is on the left and new code is on the right.
- The exact words that changed are brighter.
- Set in [dot_gitconfig.tmpl](../dot_gitconfig.tmpl), with [delta](https://github.com/dandavison/delta).

## List files

![Before: one color for everything. After: folders first, colors by type, and a git mark beside each changed or new file](images/list-before-after.svg)

- Type `ll`. Folders come first.
- `M` marks a changed file and `N` a new one.
- Set in [zshrc](../home/zshrc), with [eza](https://github.com/eza-community/eza).

## Read a file

![Before: plain text. After: the same code with colors](images/read-before-after.svg)

- `cat` colors code. For the plain one, type `\cat`.
- Set in [zshrc](../home/zshrc), with [bat](https://github.com/sharkdp/bat).

## Split the terminal

![Before: a bright green bar at the bottom. After: a quiet bar at the top with the folder name and the time](images/tmux-before-after.svg)

- Split with `Ctrl-a` then `|`, not `Ctrl-b` then `%`.
- A new pane opens in the same folder, and the tab has the folder's name.
- Set in [tmux.conf](../home/tmux.conf).

## Edit in vim

![Before: plain text with no line numbers. After: line numbers, colors, a warning beside the line, changed-line marks and the current mode](images/vim-before-after.svg)

- Warnings show beside the line while you edit.
- Already have a vim setup? Dotfiles keeps it. See [vim.md](vim.md).

## Practice for an interview

![Every day: full vim with warnings beside the lines and changed-line marks. Practice: interview vim with line numbers, colors and a minutes counter, and nothing else](images/interview-before-after.svg)

- Here both screens use dotfiles. `vim` helps you, and `vim-interview` does not.
- The plain one acts like the editor in a web interview. See [vim.md](vim.md#practice-for-an-interview).
- Set in [vimrc-interview](../home/vimrc-interview).

## Draw the pictures again

After you change one of these files, run:

```bash
python3 scripts/before-after.py        # all pictures, about 15 seconds
python3 scripts/before-after.py diff   # one picture
```

The script replaces your user name. It stops if your user or computer name is
still in a picture. Small icons in the prompt and in `ll` are left out, because
a browser cannot draw them without a Nerd Font.
