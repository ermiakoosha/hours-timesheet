// A stand-in for Supabase, for testing sync without touching the real account.
// Implements only what the two apps use, with the same rules: rows are numbered
// by the server, a bulk write is all-or-nothing and refused if its objects do
// not share the same keys, refresh tokens work once, and only members get data.
//
//   node web/mock-server.mjs [port] [static folder]
//
// Serves the site too, with config.js pointed at itself.
// Test controls: POST /_test {down, expire, legacy, seed}

import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { createHash, randomUUID } from "node:crypto";
import { dirname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const port = Number(process.argv[2] || 8799);
const root = process.argv[3] || join(dirname(fileURLToPath(import.meta.url)), "site");
const users = new Map(), access = new Map(), refresh = new Map(), records = new Map();
let rev = 0, down = false, noTable = false, noLive = false, writes = 0;
const TYPES = { html: "text/html; charset=utf-8", js: "text/javascript", mjs: "text/javascript",
                css: "text/css", png: "image/png", svg: "image/svg+xml", webmanifest: "application/manifest+json" };

const codes = [{ code: "HR-REPLACE-ME", label: "Automated checks", active: true, uses: 0, max: null }], log = [], lines = new Set();
const cut = (l) => { lines.delete(l); l.socket.destroy(); };
const say = (l, m) => { const b = Buffer.from(JSON.stringify(m)); l.socket.write(Buffer.concat([b.length < 126 ? Buffer.from([129, b.length]) : Buffer.from([129, 126, b.length >> 8, b.length & 255]), b])); };
const session = (u) => {
  const a = "at-" + randomUUID(), r = "rt-" + randomUUID();
  access.set(a, u.id); refresh.set(r, u.id);
  return { access_token: a, refresh_token: r, expires_in: 3600, user: { id: u.id, email: u.email } };
};

const server = createServer(async (req, res) => {
  const url = new URL(req.url, "http://x");
  let raw = ""; for await (const c of req) raw += c;
  const send = (code, body, type = "application/json") => {
    res.writeHead(code, { "content-type": type, "access-control-allow-origin": "*", "cache-control": "no-store",
      "access-control-allow-headers": "*", "access-control-allow-methods": "*" });
    res.end(typeof body === "string" || Buffer.isBuffer(body) ? body : JSON.stringify(body));
  };
  if (req.method === "OPTIONS") return send(204, "");
  const p = url.pathname, body = raw ? JSON.parse(raw) : {};

  if (p === "/_test") {
    if ("down" in body) down = body.down;
    if ("noTable" in body) noTable = body.noTable;
    if (body.dropLive) for (const l of [...lines]) cut(l);
    if ("noLive" in body) { noLive = body.noLive; for (const l of [...lines]) cut(l); }
    if (body.owner) { const u = [...users.values()].find((x) => x.email === body.owner); u.member = true; u.role = "owner"; }
    if (body.expire) access.clear();
    if (body.revoke) { access.clear(); refresh.clear(); }
    return send(200, { rev, writes, rows: [...records.values()].flatMap((m) => [...m.values()]) });
  }
  if (!p.startsWith("/auth/") && !p.startsWith("/rest/")) {
    if (p === "/config.js") return send(200, `export const SUPABASE_URL = location.origin;\nexport const SUPABASE_ANON_KEY = "test";\n`, TYPES.js);
    const f = join(root, normalize(p === "/" ? "/index.html" : p).replace(/^(\.\.[/\\])+/, ""));
    try { return send(200, await readFile(f), TYPES[f.split(".").pop()] || "application/octet-stream"); }
    catch { return send(404, "not found", "text/plain"); }
  }
  if (down) return send(503, { msg: "down" });

  if (p === "/auth/v1/signup") {
    if ([...users.values()].some((u) => u.email === body.email)) return send(422, { msg: "User already registered" });
    const u = { id: randomUUID(), email: body.email, password: body.password, member: false, at: new Date().toISOString() };
    users.set(u.id, u); records.set(u.id, new Map());
    return send(200, session(u));
  }
  if (p === "/auth/v1/token") {
    if (url.searchParams.get("grant_type") === "refresh_token") {
      const id = refresh.get(body.refresh_token); refresh.delete(body.refresh_token);
      return id && users.has(id) ? send(200, session(users.get(id))) : send(400, { error_description: "Invalid Refresh Token" });
    }
    const u = [...users.values()].find((u) => u.email === body.email && u.password === body.password);
    return u ? send(200, session(u)) : send(400, { error_description: "Invalid login credentials" });
  }

  const user = users.get(access.get((req.headers.authorization || "").replace("Bearer ", "")));
  if (!user) return send(401, { message: "JWT expired" });
  if (p === "/auth/v1/user") { if (body.password) user.password = body.password; return send(200, { id: user.id, email: user.email }); }
  const role = user.member ? user.role ?? "member" : null, fail = (m) => send(400, { code: "P0001", message: m });
  if (p === "/rest/v1/rpc/my_role") return send(200, JSON.stringify(role));
  if (p.startsWith("/rest/v1/rpc/admin_")) {
    if (role !== "owner" && role !== "admin") return send(403, { code: "42501", message: "admins only" });
    const did = (action) => { log.unshift({ id: log.length + 1, at: new Date().toISOString(), actor: user.email, action }); return send(204, ""); };
    const t = users.get(body.p_user), fn = p.split("/").pop();
    if (fn === "admin_overview") return send(200, { people: [...users.values()].map((u) => ({ id: u.id, email: u.email, name: records.get(u.id).get("person:me")?.data.yourName ?? "",
      role: u.role ?? "member", access: u.member, joined: u.at, seen: u.at })), codes, log: log.slice(0, 30) });
    if (fn === "admin_set_access") {
      if (!t || t === user || t.role === "owner" || (t.role === "admin" && role !== "owner")) return fail("You cannot change this person.");
      t.member = body.p_on; t.blocked = !body.p_on; if (!body.p_on) t.role = "member"; return did((body.p_on ? "Gave access to " : "Removed access for ") + t.email);
    }
    if (fn === "admin_set_role") { if (role !== "owner" || !t?.member || t === user) return fail("not allowed"); t.role = body.p_role; return did((t.role === "admin" ? "Made admin: " : "No longer admin: ") + t.email); }
    if (fn === "admin_add_code") { const c = "HR-" + randomUUID().replaceAll("-", "").slice(0, 12).toUpperCase(); codes.unshift({ code: c, label: body.p_label, active: true, uses: 0, max: body.p_max }); return did("Made invite code " + c); }
    if (fn === "admin_set_code") { codes.find((c) => c.code === body.p_code).active = body.p_on; return did((body.p_on ? "Turned on code " : "Turned off code ") + body.p_code); }
  }
  if (p === "/rest/v1/members") return send(200, user.member ? [{ user_id: user.id }] : []);
  if (p === "/rest/v1/rpc/redeem_invite") { if (/^HR-/i.test(body.p_code || "") && !user.blocked) user.member = true; return send(200, String(user.member)); }
  if (p === "/rest/v1/rpc/delete_own_account") { users.delete(user.id); records.delete(user.id); return send(204, ""); }
  if (p === "/rest/v1/records") {
    if (noTable) return send(404, { code: "PGRST205", message: "Could not find the table 'public.records'" });
    const mine = records.get(user.id);
    if (req.method === "GET") {
      if (!user.member) return send(200, []);
      const after = Number((url.searchParams.get("rev") || "gt.0").slice(3));
      return send(200, [...mine.values()].filter((r) => r.rev > after).sort((a, b) => a.rev - b.rev)
        .slice(0, Number(url.searchParams.get("limit") || 1000)));
    }
    const rows = Array.isArray(body) ? body : [body];
    const keys = Object.keys(rows[0] || {}).sort().join();
    if (rows.some((r) => Object.keys(r).sort().join() !== keys)) return send(400, { code: "PGRST102", message: "All object keys must match" });
    if (!user.member || rows.some((r) => r.user_id !== user.id)) return send(403, { code: "42501", message: "row-level security" });
    if (rows.some((r) => !["person", "job", "day", "clock", "period"].includes(r.kind) || !r.id || r.data == null)) return send(400, { code: "23514" });
    if (new Set(rows.map((r) => r.kind + r.id)).size !== rows.length) return send(500, { code: "21000", message: "cannot affect row a second time" });
    writes++;
    setTimeout(() => { for (const l of lines) if (l.uid === user.id) say(l, { topic: l.topic, event: "postgres_changes", payload: { data: { type: "UPDATE", table: "records" } }, ref: null }); }, 20);
    return send(201, rows.map((r) => {
      const row = { ...r, rev: ++rev, updated_at: new Date().toISOString().replace("Z", "+00:00") };
      mine.set(r.kind + ":" + r.id, row); return row;
    }));
  }
  send(404, { message: "no such route" });
});
// Supabase's live line, as far as the apps use it: join, heartbeat, "a row changed".
server.on("upgrade", (req, socket) => {
  if (down || noLive || !req.url.startsWith("/realtime/v1/websocket")) return socket.destroy();
  socket.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "
    + createHash("sha1").update(req.headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64") + "\r\n\r\n");
  const l = { socket, uid: null, topic: "" }; lines.add(l); let buf = Buffer.alloc(0);
  socket.on("close", () => lines.delete(l)); socket.on("error", () => cut(l));
  socket.on("data", (d) => {
    buf = Buffer.concat([buf, d]);
    while (buf.length >= 6) {
      let n = buf[1] & 127, at = 2; if (n === 126) { if (buf.length < 8) return; n = buf.readUInt16BE(2); at = 4; }
      if (buf.length < at + 4 + n) return;
      const op = buf[0] & 15, mask = buf.subarray(at, at + 4), text = Buffer.from(buf.subarray(at + 4, at + 4 + n)).map((b, i) => b ^ mask[i % 4]).toString();
      buf = buf.subarray(at + 4 + n);
      if (op === 8) return cut(l); if (op !== 1) continue;
      const m = JSON.parse(text);
      if (m.event === "phx_join") {
        const id = access.get(m.payload.access_token); l.topic = m.topic;
        say(l, { topic: m.topic, event: "phx_reply", payload: { status: id ? "ok" : "error", response: {} }, ref: m.ref });
        if (id && m.payload.config.postgres_changes[0].filter === `user_id=eq.${id}`) { l.uid = id; say(l, { topic: m.topic, event: "system", payload: { status: "ok", message: "Subscribed to PostgreSQL", extension: "postgres_changes" }, ref: null }); }
      } else if (m.event === "heartbeat") say(l, { topic: "phoenix", event: "phx_reply", payload: { status: "ok", response: {} }, ref: m.ref });
    }
  });
});
server.listen(port, "127.0.0.1", () => console.log(`stand-in on http://localhost:${port}`));
