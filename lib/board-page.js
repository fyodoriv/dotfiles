// One render of a thread. The URL identifies the last visible post, so
// live updates do not shift an older page. Filters already ran upstream.
function boardPage(entries, anchor) {
  const size = 15;
  const total = entries.length;
  const end = (anchor && entries.findIndex(entry => entry.id === anchor) + 1) || total;
  const start = Math.max(0, end - size);
  const older = entries[start - 1]?.id;
  const newer = end < total ? entries[Math.min(end + size, total) - 1].id : null;

  return {
    items: entries.slice(start, end), older, newer,
    canMark(thread, seen) {
      // Advance only over contiguous, displayed posts. Never rewind on Older.
      return total === thread.entries.length && end > 0 &&
        Number(entries[end - 1].id) > seen && (!start || Number(entries[start - 1].id) <= seen);
    },
    nav(thread) {
      if (!older && !newer) return '';
      const link = (label, id) => {
        const url = '#/thread/' + encodeURIComponent(thread) + (id ? '?e=' + encodeURIComponent(id) : '');
        return `<a href="${url}">${label}</a>`;
      };
      return `<nav class="board-pages" aria-label="Thread pages">
        ${older ? link('Older', older) : ''}
        <span>${start + 1}–${end} of ${total}</span>
        ${newer ? link('Newer', newer) + link('Latest') : ''}
      </nav>`;
    }
  };
}

if (typeof module !== 'undefined') module.exports = boardPage;
