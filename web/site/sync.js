// Keeps this browser and the account the same. Mirrors the Mac app's
// StoreController+Sync.swift; the two follow the same three rules.
//
//   1. An edit made here and not yet sent always goes up.
//   2. Anything else is whatever the server says.
//   3. The server not having something means send it, never delete it.
//
// Every edit is saved in the browser before it is sent, so closing the tab or
// losing the connection costs nothing.

import { LoginRejected, NeedsTable, Unreachable } from "./api.js";
import { createLive } from "./live.js";

const keyOf = (kind, id) => `${kind}:${id}`;

export function createSync(api, { storage = globalThis.localStorage, onChange = () => {}, onStatus = () => {} } = {}) {
  let rows = new Map(), cursor = 0, compared = false, uid = null, running = null, again = false, timer = null, soon = null, stamp = 0;
  let status = { state: "off", waiting: 0, at: 0 };

  // With the live line up, the regular check is only a safety net.
  const live = createLive(api, { onChange: () => sync(), onState: () => { if (timer !== null) beat(); } });
  const slot = () => `hours.v5.${uid}`;
  // Two tabs share one saved copy. Each notes the edits it has sent, so the
  // other neither sends one a second time, on top of something newer, nor
  // writes over one that is still waiting.
  const newStamp = () => `${Date.now()}.${++stamp}.${Math.random().toString(36).slice(2, 8)}`;
  const saved = (k) => { try { return JSON.parse(storage.getItem(k)) ?? []; } catch { return []; } };
  const sentStamps = () => saved(`hours.sent.${uid}`);
  function save(sent = []) {
    const known = [...sentStamps(), ...sent], done = new Set(known), all = new Map(rows);
    for (const r of saved(slot())) { const k = keyOf(r.kind, r.id); if (r.dirty && !done.has(r.dirty) && !all.get(k)?.dirty) all.set(k, r); }
    try {
      if (sent.length) storage.setItem(`hours.sent.${uid}`, JSON.stringify(known.slice(-1000)));
      storage.setItem(slot(), JSON.stringify([...all.values()]));
    } catch { /* full or private: memory still holds it */ }
  }
  const dirty = () => [...rows.values()].filter((r) => r.dirty);
  function tell(state) {
    status = { state, waiting: dirty().length, at: state === "synced" ? Date.now() : status.at };
    onStatus(status);
  }

  /** Several rows as one change: they are sent together and land together. */
  function put(changes) {
    for (const { kind, id, data } of changes) {
      const k = keyOf(kind, id), old = rows.get(k);
      rows.set(k, { ...old, kind, id, data: data ?? {}, deleted_at: data === null ? new Date().toISOString() : null,
                    dirty: newStamp() });
    }
    save(); onChange();
    if (status.state !== "lapsed" && status.state !== "off") tell(status.state === "synced" ? "sending" : status.state);
    clearTimeout(soon); soon = setTimeout(sync, 150);
  }

  async function cycle() {
    // Another tab already sent this one. The server's version is the truth now.
    const done = new Set(sentStamps());
    for (const [k, r] of rows) if (r.dirty && done.has(r.dirty)) { rows.set(k, { ...r, dirty: undefined, rev: 0 }); cursor = 0; }
    const complete = !compared;
    const got = await api.pull(cursor);
    let changed = false;
    for (const r of got) {
      cursor = Math.max(cursor, r.rev);
      const k = keyOf(r.kind, r.id), mine = rows.get(k);
      if (mine?.dirty || (mine?.rev ?? 0) >= r.rev) continue;
      rows.set(k, r); changed = true;
    }
    if (complete) {
      compared = true;
      const there = new Set(got.map((r) => keyOf(r.kind, r.id)));
      for (const [k, r] of rows) if (!there.has(k) && !r.dirty) { rows.set(k, { ...r, dirty: newStamp() }); changed = true; }
    }
    const sending = dirty();
    if (sending.length) tell("sending");
    for (let i = 0; i < sending.length; i += 400) {
      const batch = sending.slice(i, i + 400);
      const back = new Map((await api.push(batch)).map((r) => [keyOf(r.kind, r.id), r]));
      for (const sent of batch) {
        const k = keyOf(sent.kind, sent.id), now = rows.get(k), s = back.get(k);
        // Edited again while this was in the air: keep the newer edit queued.
        if (!s || !now) continue;
        rows.set(k, now.dirty === sent.dirty ? s : { ...now, rev: s.rev });
      }
      save(batch.map((r) => r.dirty));
    }
    if (changed) save();
    if (changed) onChange();
  }

  function sync() {
    if (!uid) return Promise.resolve();
    if (running) { again = true; return running; }
    running = (async () => {
      do {
        again = false;
        try { await cycle(); tell(dirty().length ? "sending" : "synced"); }
        catch (e) {
          if (e instanceof LoginRejected) { stop(); tell("lapsed"); }
          else if (e instanceof NeedsTable) tell("table");
          else if (e instanceof Unreachable) tell("offline");
          else { console.error("sync", e); tell("error"); }
          return;
        }
      } while (again);
    })().finally(() => { running = null; });
    return running;
  }

  const beat = () => {
    clearTimeout(timer);
    const hidden = globalThis.document?.hidden;
    timer = setTimeout(async () => { await sync(); if (uid && timer !== null) beat(); }, hidden ? 60000 : live.up ? 20000 : 4000);
  };
  const wake = () => { if (uid && !globalThis.document?.hidden) { live.nudge(); sync(); beat(); } };
  function stop() { clearTimeout(timer); clearTimeout(soon); timer = null; live.close(); }

  if (globalThis.document) {
    document.addEventListener("visibilitychange", wake);
    addEventListener("online", wake); addEventListener("focus", wake);
  }

  return {
    get status() { return status; },
    get rows() { return rows; },
    get live() { return live.up; },
    put, sync,
    /** Opens this account's saved copy at once, then catches up in the background. */
    open(userId, { poll = true } = {}) {
      uid = userId; cursor = 0; compared = false; rows = new Map();
      try { for (const r of JSON.parse(storage.getItem(slot())) ?? []) rows.set(keyOf(r.kind, r.id), r); } catch { /* start empty */ }
      onChange(); tell("connecting");
      if (poll) { beat(); live.open(userId); }
      return sync();
    },
    close({ forget = false } = {}) {
      stop();
      if (forget && uid) try { storage.removeItem(slot()); storage.removeItem(`hours.sent.${uid}`); } catch { /* nothing to remove */ }
      uid = null; rows = new Map(); tell("off");
    },
  };
}
