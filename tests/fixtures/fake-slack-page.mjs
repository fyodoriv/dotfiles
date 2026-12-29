// Fake Slack page for slack-draft tests. It runs a page script (the text of
// an expression, as `agent-tab eval` sends it) against a tiny fake DOM and
// prints the value like agent-tab does. State lives in files, so later calls
// see earlier clicks.
//   DRAFTS_JSON   file: [{"to": "...", "body": "..."}]
//   FAKE_CONFIRM  set: a delete click opens a confirm modal; the row goes
//                 only after the modal is clicked
//   FAKE_NO_DELETE_BUTTON  set: rows have no delete button
//   INPUT_STATE   file: "1" when the main composer file input exists
//   FAKE_INPUT_AFTER_CLICK  set: the input appears only after the attach click
//   SEND_HIT  file: records a click on the icon-only Send button
// FAKE_STUCK_MODAL: a delete click hides the row but the dialog stays open.
// FAKE_OLD_DELETE_DIALOG: a "Delete message?" dialog is open before the click.
// FAKE_DECOY: another modal (with its own confirm button) is open too;
// its click writes the file DECOY_HIT.
// Selectors are told apart by marker: dialog, _delete, _to, _body,
// type=file, attach, else a draft row.
// Usage: node fake-slack-page.mjs '<script>'
import fs from "node:fs";
import vm from "node:vm";

const file = process.env.DRAFTS_JSON;
const load = () => (file ? JSON.parse(fs.readFileSync(file, "utf8")) : []);
let busy = process.env.FAKE_BUSY_BEFORE_DELETE && process.argv[2].includes("  b.click();");
let lateRows = false;
const save = rows => {
  if (file) fs.writeFileSync(file, JSON.stringify(rows));
  busy = process.env.FAKE_BUSY_AFTER_DELETE;
};
const pageState = () => process.env.PAGE_STATE ? fs.readFileSync(process.env.PAGE_STATE, "utf8").trim() : "drafts";
const location = new URL(process.env.FAKE_SLACK_URL || `https://app.slack.com/client/TFIXTURE/${pageState()}`);
let pending = null;
let openDialog = null;  // the delete dialog opened by a click (one object, so identity is stable)
// FAKE_OLD_DELETE_DIALOG: a "Delete message?" dialog open before any click.
const oldDialog = process.env.FAKE_OLD_DELETE_DIALOG
  ? { innerText: "Delete message?", querySelector: () => el("", () => fs.writeFileSync(process.env.DECOY_HIT, "1")) }
  : null;

const el = (text, onClick) => ({ innerText: text, click: onClick || (() => {}) });
// Deletes by POSITION in the list at query time, like a virtualized list: a
// script that reuses a stale row removes the wrong draft.
const rowEl = (r, i) => ({
  getAttribute: name => name === "aria-setsize" ? r.size : null,
  dataset: { draftId: r.id, channelId: r.channel, threadTs: r.thread },
  innerText: `To: ${r.to}\n${r.body}`,
  querySelector(sel) {
    if (sel.includes("_delete")) {
      if (process.env.FAKE_NO_DELETE_BUTTON) return null;
      return el("", () => {
        if (process.env.FAKE_STUCK_MODAL) {
          // The row hides, but the dialog never closes.
          const cur = load(); cur.splice(i, 1); save(cur);
          openDialog = { innerText: "Delete draft?", querySelector: () => el("", () => {}) };
          return;
        }
        if (process.env.FAKE_CONFIRM) {
          pending = i;
          const confirm = () => {
            const cur = load(); cur.splice(pending, 1); save(cur); pending = null; openDialog = null;
          };
          openDialog = {
            innerText: "Delete draft?",
            querySelector: () => {
              if (process.env.FAKE_CONFIRM_VARIANT === "button") return null;
              if (process.env.FAKE_CONFIRM_VARIANT === "send") {
                return el("Send", () => fs.writeFileSync(process.env.DECOY_HIT, "1"));
              }
              return el("Delete", confirm);
            },
            querySelectorAll: () => [el("Cancel"), el("Delete", confirm)],
          };
          return;
        }
        const cur = load(); cur.splice(i, 1); save(cur);
      });
    }
    if (sel.includes("_to")) return r.to === undefined ? null : {
      ...el(r.to), dataset: { channelId: r.toChannel },
    };
    if (sel.includes("_body")) return r.body === undefined ? null : {
      ...el(r.body),
      childNodes: r.parts?.map(part => typeof part === "string"
        ? { nodeType: 3, textContent: part }
        : part.alt !== undefined ? { tagName: "IMG", alt: part.alt }
        : { dataset: part, innerText: "@display", childNodes: [] }),
    };
    return null;
  },
});

const document = {
  querySelectorAll(sel) {
    if (sel.includes("dialog")) {
      // Another modal first (FAKE_DECOY), then the delete dialog while pending.
      const out = [];
      if (process.env.FAKE_DECOY) {
        out.push({ innerText: "Leave channel?", querySelector: () => el("", () => fs.writeFileSync(process.env.DECOY_HIT, "1")) });
      }
      if (oldDialog) out.push(oldDialog);
      if (openDialog) out.push(openDialog);
      return out;
    }
    if (process.env.FAKE_LATE_ROWS && !fs.existsSync(process.env.FAKE_LATE_ROWS)) {
      lateRows = true;
      fs.writeFileSync(process.env.FAKE_LATE_ROWS, "1");
      return [];
    }
    return pageState() === "drafts" ? load().map(rowEl) : [];
  },
  querySelector(sel) {
    if (sel.includes("drafts_empty_state")) return !load().length && !process.env.FAKE_LOADING ? el("") : null;
    if (sel.includes("drafts_page")) {
      if (pageState() !== "drafts" || process.env.FAKE_DRAFTS_NEVER_READY) return null;
      return {
        getAttribute(name) {
          if (name === "aria-busy" && busy) {
            busy = false;
            return "true";
          }
          if (name !== "aria-rowcount" || process.env.FAKE_LOADING || process.env.FAKE_NO_TOTAL) return null;
          if (lateRows && process.env.FAKE_EARLY_ZERO) return "0";
          return String(load().length);
        },
      };
    }
    const state = () => fs.existsSync(process.env.INPUT_STATE || "") && fs.readFileSync(process.env.INPUT_STATE, "utf8").trim() === "1";
    if (sel.includes("thread")) {
      if (!process.env.FAKE_THREAD || !sel.includes(process.env.FAKE_THREAD)) return null;
      if (sel.includes("type=file")) return state() ? el("") : null;
    }
    if (sel.includes("type=file")) return state() ? el("") : null;
    // querySelector picks the first matching element in document order.
    // Put Send before both attachment buttons, even for a selector list.
    if (sel.includes("composer_send_button")) {
      return el("", () => fs.writeFileSync(process.env.SEND_HIT, "1"));
    }
    if (sel.includes("shortcuts_attach_button") || sel.includes("composer_attach_button")) {
      return el("", () => { if (process.env.FAKE_INPUT_AFTER_CLICK) fs.writeFileSync(process.env.INPUT_STATE, "1"); });
    }
    return null;
  },
};

const value = await vm.runInNewContext(process.argv[2], { document, location, URL, setTimeout, Promise, JSON, String, RegExp });
console.log(typeof value === "string" ? value : JSON.stringify(value));
