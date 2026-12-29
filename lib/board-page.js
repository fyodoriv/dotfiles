// One render of a thread. A link pins the first or last visible post, so
// live updates do not shift an older page. Filters already ran upstream.
function boardPage(entries, anchor, from) {
  const size = 15;
  const total = entries.length;
  const first = from ? entries.findIndex(entry => entry.id === from) : -1;
  const last = anchor ? entries.findIndex(entry => entry.id === anchor) : -1;
  const end = first >= 0 ? Math.min(first + size, total) : (last + 1 || total);
  const start = first >= 0 ? first : Math.max(0, end - size);
  const older = entries[start - 1]?.id;
  const newer = entries[end]?.id;

  return {
    // Reverse just the displayed page. Cursors and read tracking use the original order.
    items: entries.slice(start, end).reverse(), older, newer,
    canMark(thread, seen) {
      // Advance only over contiguous, displayed posts. Never rewind on Older.
      return total === thread.entries.length && end > 0 &&
        Number(entries[end - 1].id) > seen && (!start || Number(entries[start - 1].id) <= seen);
    },
    nav(thread) {
      if (!older && !newer) return '';
      const link = (label, id, param = 'e') => {
        const url = '#/thread/' + encodeURIComponent(thread) + (id ? '?' + param + '=' + encodeURIComponent(id) : '');
        return `<a href="${url}">${label}</a>`;
      };
      return `<nav class="board-pages" aria-label="Thread pages">
        ${older ? link('Older', older) : ''}
        <span>${total - end + 1}–${total - start} of ${total}</span>
        ${newer ? link('Newer', newer, 'from') : ''}
        ${newer || anchor || from ? link('Latest') : ''}
      </nav>`;
    }
  };
}

if (typeof module !== 'undefined') module.exports = boardPage;
