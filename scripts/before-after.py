#!/usr/bin/env python3
"""Draw the before and after pictures in docs/before-after.md.

Usage: python3 scripts/before-after.py [scene ...]    all scenes when none is named

Each scene runs the same real task twice in tmux: once with macOS factory
settings, once with this repo's files. The screens go to docs/images/<scene>-before-after.svg.
The home folder and the files are made up. Your user and computer name are
replaced, and the script stops when one of them is left in a picture.

Needs tmux and the tools that dotfiles installs (eza, bat, delta, starship).
The vim scene also needs the vim plugins from `dotfiles apply`.
"""
import concurrent.futures
import getpass
import html
import os
import pathlib
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
OUT = REPO / "docs/images"
REAL_HOME = pathlib.Path.home()
CELL_W, CELL_H = 8.4, 19
FG, BG = "#cdd6f4", "#1e1e2e"
P16 = ["#45475a", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#f5c2e7", "#94e2d5", "#bac2de",
       "#585b70", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#f5c2e7", "#94e2d5", "#a6adc8"]
OLD_CODE = """def total(prices):
    result = 0
    for price in prices:
        result += price
    return result


print(total([3, 4]))
"""
NEW_CODE = """import os


def total(prices, tax=0.13):
    result = 0
    for price in prices:
        result += price
    return result * (1 + tax)


print(total([3, 4]))
"""
# name: (label, columns, rows, factory keys, dotfiles keys). Each key step is
# (seconds to wait after it, tmux keys). A shell scene starts in a small git repo.
SCENES = {
    "prompt": ("The prompt", 78, 5,
               [(1, "cd src", "Enter"), (1, "git com")],
               [(1.5, "cd src", "Enter"), (1.5, "git com")]),
    "diff": ("git diff", 104, 24,
             [(1.5, "git --no-pager diff", "Enter")],
             [(2, "git diff", "Enter")]),
    "list": ("A list of files", 78, 12,
             [(1, "ls -la", "Enter")],
             [(1.5, "ll", "Enter")]),
    "read": ("Read a file", 78, 17,
             [(1, "cat shop.py", "Enter")],
             [(1.5, "cat shop.py", "Enter")]),
    "tmux": ("tmux", 78, 9,
             [(2, "tmux -L inner -f /dev/null new -s work", "Enter"), (1, "printf '\\033]2;mac\\007'; PS1='$ '; clear", "Enter"), (1.5, "C-b", "%"), (1, "printf '\\033]2;mac\\007'; PS1='$ '; clear", "Enter"), (1.5, "git status -s", "Enter")],
             [(2.5, "tmux -L inner new -s work", "Enter"), (2.5, "C-a", "|"), (1.5, "git status -s", "Enter")]),
    "vim": ("vim", 78, 17,
            [(1.5, "exec /usr/bin/vim shop.py", "Enter"), (1, "1G"), (.5, "5Go"), (.5, "count = 0", "Escape"), (.6, "A")],
            [(2.5, "exec /usr/bin/vim shop.py", "Enter"), (1.2, "1G"), (.5, "5Go"), (2.2, "count = 0", "Escape"), (.6, "A")]),
    "interview": ("full vim and interview vim", 78, 17,
                  [(2.5, "exec /usr/bin/vim shop.py", "Enter"), (1.2, "1G"), (.5, "5Go"), (2.2, "count = 0", "Escape"), (.6, "A")],
                  [(1.5, "vim-interview shop.py", "Enter"), (.5, "1G"), (.5, "5Go"), (.5, "count = 0", "Escape"), (.6, "A")]),
}
# Scenes where both screens use dotfiles, with their own titles.
BOTH = {"interview": ("Every day: full vim", "Practice: interview vim")}


def tmux(base, *args):
    """Each screen has its own tmux server, so all of them can be drawn at once."""
    return subprocess.run(["tmux", "-S", str(base / "outer"), *args], check=False, capture_output=True, text=True).stdout


def make_home(home, dotfiles):
    """A made-up home with one small git repo, and the dotfiles links when asked."""
    work = home / "shop"
    (work / "src").mkdir(parents=True)
    (work / "src/cart.py").write_text(OLD_CODE)
    (work / "README.md").write_text("# Shop\n")

    def git(*args):
        env = {"PATH": os.environ["PATH"], "HOME": str(home), "GIT_CONFIG_GLOBAL": "/dev/null"}
        subprocess.run(["git", "-c", "user.name=you", "-c", "user.email=you@example.com", *args], cwd=work, env=env, check=True, capture_output=True)

    (work / "shop.py").write_text(OLD_CODE)
    git("init", "-q", "-b", "main")
    git("add", "README.md", "shop.py", "src/cart.py")
    git("commit", "-qm", "First version")
    (work / "shop.py").write_text(NEW_CODE)
    (work / "notes.txt").write_text("Ask about tax\n")
    if not dotfiles:
        return work
    (home / ".zsh_history").write_text(": 1767000000:0;git commit -m 'Add tax'\n")
    for name, target in {".zshrc": "home/zshrc", ".zshenv": "home/zshenv", ".tmux.conf": "home/tmux.conf", ".vimrc": "home/vimrc"}.items():
        (home / name).symlink_to(REPO / target)
    (home / ".config").mkdir()
    (home / ".config/starship.toml").symlink_to(REPO / "dot_config/starship.toml")
    config = subprocess.run(["chezmoi", "execute-template", "--source", str(REPO)], input=(REPO / "dot_gitconfig.tmpl").read_text(), capture_output=True, text=True, check=True).stdout
    (home / ".gitconfig").write_text(config)
    plugins = REAL_HOME / ".vim/pack/dotfiles"
    if plugins.is_dir():
        (home / ".vim/pack").mkdir(parents=True)
        (home / ".vim/pack/dotfiles").symlink_to(plugins)
    # vimrc asks `defaults` for light or dark. Always draw dark.
    (home / "bin").mkdir()
    (home / "bin/defaults").write_text("#!/bin/bash\necho Dark\n")
    (home / "bin/defaults").chmod(0o755)
    return work


def screen(name, dotfiles):
    _, cols, rows, factory_keys, dotfiles_keys = SCENES[name]
    keys_to_send = dotfiles_keys if dotfiles else factory_keys
    dotfiles = dotfiles or name in BOTH
    base = pathlib.Path(tempfile.mkdtemp()).resolve()
    try:
        work = make_home(base / "you", dotfiles)
        env = ["env", "-i", f"HOME={base / 'you'}", "USER=you", "LOGNAME=you", "TERM=xterm-256color", "COLORTERM=truecolor",
               "LANG=en_US.UTF-8", "SHELL=/bin/zsh", f"FNM_DIR={REAL_HOME / '.local/share/fnm'}", f"TMUX_TMPDIR={base}", "PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"]
        tmux(base, "-f", "/dev/null", "new-session", "-d", "-x", str(cols), "-y", str(rows), "-c", str(work), *env, "/bin/zsh", "-i")
        tmux(base, "set", "-g", "status", "off")
        tmux(base, "set", "-ga", "terminal-overrides", ",*:Tc")
        time.sleep(4 if dotfiles else 1)
        if not dotfiles:  # the factory prompt, with made-up names
            tmux(base, "send-keys", "PS1='you@mac %1~ %# '", "Enter")
        tmux(base, "send-keys", "clear", "Enter")
        time.sleep(1)
        for wait, *keys in keys_to_send:
            tmux(base, "send-keys", *keys)
            time.sleep(wait)
        text = tmux(base, "capture-pane", "-e", "-p")
        subprocess.run(["tmux", "-L", "inner", "kill-server"], check=False, env={**os.environ, "TMUX_TMPDIR": str(base)}, capture_output=True)
        return clean(text.rstrip("\n").split("\n"))
    finally:
        tmux(base, "kill-server")
        shutil.rmtree(base, ignore_errors=True)


def clean(lines):
    """Replace the user name at the same width, and drop icons that only a Nerd Font can draw."""
    user = getpass.getuser()
    lines = [re.sub("[\ue000-\uf8ff\U000f0000-\U000fffff]", " ", line.replace(user, "you".ljust(len(user)))) for line in lines]
    plain = re.sub(r"\x1b\[[\d;:]*m", "", "\n".join(lines)).lower()
    for private in {user, socket.gethostname().split(".")[0], REAL_HOME.name}:
        if private.lower() in plain:
            sys.exit("a private name is still in the picture; nothing was saved")
    return lines


def color256(n):
    if n < 16:
        return P16[n]
    if n > 231:
        return "#" + f"{8 + (n - 232) * 10:02x}" * 3
    n, steps = n - 16, (0, 95, 135, 175, 215, 255)
    return f"#{steps[n // 36]:02x}{steps[n // 6 % 6]:02x}{steps[n % 6]:02x}"


def apply_codes(codes, style):
    i = 0
    while i < len(codes):
        n = codes[i]
        if n == 0:
            style.clear()
        elif n in (1, 7):
            style["bold" if n == 1 else "reverse"] = True
        elif n in (22, 27):
            style.pop("bold" if n == 22 else "reverse", None)
        elif n in (39, 49):
            style.pop("fg" if n == 39 else "bg", None)
        elif n in (38, 48):
            key = "fg" if n == 38 else "bg"
            if codes[i + 1] == 5:
                style[key] = color256(codes[i + 2])
                i += 2
            else:
                style[key] = "#" + "".join(f"{part:02x}" for part in codes[i + 2:i + 5])
                i += 4
        else:
            for first, key, offset in ((30, "fg", 0), (40, "bg", 0), (90, "fg", 8), (100, "bg", 8)):
                if first <= n < first + 8:
                    style[key] = P16[n - first + offset]
        i += 1


def cells(line, style):
    row = []
    # Colors, links and character sets are escape codes; the rest is text.
    for m in re.finditer(r"\x1b\[([\d;:]*)m|\x1b\]8;.*?(?:\x1b\\|\x07)|\x1b[()][A-Z0-9]|[\x0e\x0f]|(.)", line):
        if m.group(2):
            row.append((m.group(2), dict(style)))
        elif m.group(1) is not None:
            apply_codes([int(x or 0) for x in re.split("[;:]", m.group(1))], style)
    return row


def panel(lines, top, title, cols, rows):
    out = [f'<text x="16" y="{top + 18}" class="t">{html.escape(title)}</text>',
           f'<rect x="10" y="{top + 28}" width="{cols * CELL_W + 20:.0f}" height="{rows * CELL_H + 16}" rx="8" fill="{BG}" stroke="#45475a"/>']
    style = {}
    for number, line in enumerate(lines[:rows]):
        y, row, i = top + 36 + number * CELL_H, cells(line, style), 0
        while i < len(row):
            look, j = row[i][1], i
            while j < len(row) and row[j][1] == look:
                j += 1
            text = "".join(char for char, _ in row[i:j])
            fg, bg = look.get("fg", FG), look.get("bg", BG)
            if look.get("reverse"):
                fg, bg = bg, fg
            x = 20 + i * CELL_W
            if bg != BG:
                out.append(f'<rect x="{x:.1f}" y="{y}" width="{(j - i) * CELL_W:.1f}" height="{CELL_H}" fill="{bg}"/>')
            word = text.strip()
            if word:
                x += (len(text) - len(text.lstrip())) * CELL_W
                bold = ' font-weight="bold"' if look.get("bold") else ""
                out.append(f'<text x="{x:.1f}" y="{y + 14}" fill="{fg}" textLength="{len(word) * CELL_W:.1f}"{bold}>{html.escape(word).replace(" ", chr(160))}</text>')
            i = j
    return out


def draw(name, before, after):
    label, cols, rows = SCENES[name][:3]
    titles = BOTH.get(name, ("Before: factory settings", "After: with dotfiles"))
    height, width = rows * CELL_H + 62, round(cols * CELL_W + 40)
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {2 * height + 6}" width="{width}" role="img" aria-label="{label}: {titles[0]}, then {titles[1]}" font-family="ui-monospace, Menlo, Consolas, monospace" font-size="14">',
           '<style>.t{font:600 15px system-ui,sans-serif;fill:#cdd6f4}</style>',
           f'<rect width="{width}" height="{2 * height + 6}" rx="10" fill="#11111b"/>',
           *panel(before, 0, titles[0], cols, rows), *panel(after, height, titles[1], cols, rows), "</svg>"]
    OUT.mkdir(exist_ok=True)
    path = OUT / f"{name}-before-after.svg"
    path.write_text("\n".join(svg) + "\n")
    print(f"== {path.relative_to(REPO)}")
    print(re.sub(r"\x1b\[[\d;:]*m|\x1b\]8;.*?(?:\x1b\\|\x07)", "", "\n".join([*before, "-" * cols, *after])))


if __name__ == "__main__":
    names = sys.argv[1:] or list(SCENES)
    if unknown := [name for name in names if name not in SCENES]:
        sys.exit(f"unknown scene {', '.join(unknown)}; choose from {', '.join(SCENES)}")
    with concurrent.futures.ThreadPoolExecutor() as pool:
        screens = {(name, side): pool.submit(screen, name, side) for name in names for side in (False, True)}
    lines = {key: future.result() for key, future in screens.items()}  # one bad screen saves no picture
    for name in names:
        draw(name, lines[name, False], lines[name, True])
