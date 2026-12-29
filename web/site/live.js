// A line held open to the account. The server says "something changed" the
// moment another device writes, and that is all it is used for: the change
// itself is still fetched by the ordinary sync. If this line drops, nothing is
// lost; the regular checks in sync.js carry on.

const TOPIC = "realtime:hours";

export function createLive(api, { onChange, onState = () => {}, Socket = globalThis.WebSocket } = {}) {
  let ws = null, uid = null, beat = null, retry = null, tries = 0, ref = 0, answered = true, token = null, up = false;
  const say = (v) => { if (v !== up) { up = v; onState(v); } };
  const send = (topic, event, payload) => ws?.readyState === 1 && ws.send(JSON.stringify({ topic, event, payload, ref: String(++ref) }));

  function connect() {
    clearTimeout(retry); retry = null;
    if (!uid || ws || !Socket) return;
    let s; try { s = new Socket(api.liveURL); } catch { return again(); }
    ws = s; answered = true;
    s.onopen = () => {
      token = api.token;
      send(TOPIC, "phx_join", { access_token: token, config: { broadcast: { self: false }, presence: { key: "" },
        postgres_changes: [{ event: "*", schema: "public", table: "records", filter: `user_id=eq.${uid}` }] } });
      beat = setInterval(() => {
        if (!answered) return drop();
        answered = false; send("phoenix", "heartbeat", {});
        if (api.token && api.token !== token) { token = api.token; send(TOPIC, "access_token", { access_token: token }); }
      }, 20000);
    };
    s.onmessage = (m) => {
      let d; try { d = JSON.parse(m.data); } catch { return; }
      if (d.topic === "phoenix") { answered = true; return; }
      if (d.topic !== TOPIC) return;
      if (d.event === "postgres_changes") onChange();
      // Listening from now on. Fetch once more for anything written just before.
      else if (d.event === "system" && d.payload?.status === "ok") { tries = 0; say(true); onChange(); }
      else if (d.event === "phx_error" || d.event === "phx_close" || d.payload?.status === "error") drop();
    };
    s.onclose = s.onerror = () => { if (ws === s) drop(); };
  }
  function drop() {
    const s = ws; ws = null; clearInterval(beat);
    if (s) { s.onclose = s.onerror = s.onmessage = s.onopen = null; try { s.close(); } catch { /* already gone */ } }
    const was = up; say(false);
    // The usual reason is an expired login; an ordinary sync renews it.
    if (uid && was) onChange();
    again();
  }
  function again() { if (uid && !retry) retry = setTimeout(connect, Math.min(60000, 1000 * 2 ** tries++)); }

  return {
    get up() { return up; },
    open(userId) { if (uid === userId) return; uid = userId; tries = 0; connect(); },
    /** Back in view, or back online: no reason to sit out the wait. */
    nudge() { if (uid && !ws) { tries = 0; clearTimeout(retry); retry = null; connect(); } },
    close() { uid = null; clearTimeout(retry); retry = null; if (ws) drop(); },
  };
}
