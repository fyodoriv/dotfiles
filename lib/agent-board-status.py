"""Report whether this machine's agent message board works.

Prints one line, ``state<TAB>detail``. The state is ``ok``, ``missing``,
``old-python`` or ``broken``. It reads the schema and row counts, never the
text of a post. It runs on old Python too, so it can name an old Python.
"""

import os
import shutil
import sqlite3
import sys
import time

MINIMUM = (3, 10)
BUDGET_SECONDS = 0.5
# The wrapper of agentbrew#2675 always uses this file.
DATABASE = "~/.agent-board/board.db"


def read_counts(path):
    """Return (threads, posts). Raise sqlite3.DatabaseError on a bad file."""
    uri = "file:{}?mode=ro".format(
        path.replace("%", "%25").replace("?", "%3f").replace("#", "%23")
    )
    connection = sqlite3.connect(uri, uri=True, timeout=0.2)
    try:
        deadline = time.monotonic() + BUDGET_SECONDS
        connection.set_progress_handler(lambda: time.monotonic() > deadline, 1000)
        if connection.execute("PRAGMA quick_check(1)").fetchone()[0] != "ok":
            raise sqlite3.DatabaseError("integrity check failed")
        return tuple(
            connection.execute("SELECT COUNT(*) FROM " + table).fetchone()[0]
            for table in ("threads", "entries")
        )
    finally:
        connection.close()


def status(env):
    if not shutil.which("agent-board", path=env.get("PATH")):
        fallback = os.path.expanduser("~/.local/bin/agent-board")
        if not os.access(fallback, os.X_OK):
            return "missing", "the agent-board command is not installed"
    if sys.version_info < MINIMUM:
        return "old-python", "python3 is {}.{}, the board needs {}.{} or newer".format(
            sys.version_info[0], sys.version_info[1], MINIMUM[0], MINIMUM[1]
        )
    path = os.path.expanduser(DATABASE)
    if not os.path.exists(path):
        return "ok", "no posts yet"
    try:
        threads, posts = read_counts(path)
    except sqlite3.Error as error:
        # A busy or slow board is not a broken board.
        text = str(error)
        if "locked" in text or "busy" in text or "interrupted" in text:
            return "ok", "busy, counts not read"
        return "broken", "the board database cannot be read"
    return "ok", "threads: {}, posts: {}".format(threads, posts)


if __name__ == "__main__":
    print("\t".join(status(os.environ)))
