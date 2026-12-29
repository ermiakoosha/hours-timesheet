// Talks to the account: sign in, stay signed in, read and write rows.
// No SDK and no build step; it is two small REST APIs.

const KEY = "hours.session";
export class LoginRejected extends Error {}
export class Unreachable extends Error {}
export class NeedsTable extends Error {}

export function createApi(url, anonKey, storage = globalThis.localStorage) {
  const base = String(url).replace(/\/+$/, "");
  let session = read();

  function read() { try { return JSON.parse(storage.getItem(KEY)) || null; } catch { return null; } }
  function keep(s) {
    session = s;
    try { s ? storage.setItem(KEY, JSON.stringify(s)) : storage.removeItem(KEY); } catch { /* private window */ }
  }

  async function reach(path, init = {}) {
    let res;
    try { res = await fetch(base + path, { ...init, signal: AbortSignal.timeout(20000) }); }
    catch { throw new Unreachable("offline"); }
    if (res.status >= 500 || res.status === 429) throw new Unreachable(String(res.status));
    return res;
  }

  async function auth(path, body) {
    const res = await reach(path, {
      method: "POST", headers: { apikey: anonKey, "Content-Type": "application/json" }, body: JSON.stringify(body),
    });
    const out = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(out.error_description || out.msg || out.message || `Sign-in failed (${res.status}).`);
    if (!out.access_token) throw new Error("Check your email to confirm the account, then sign in.");
    keep(out);
    return out;
  }

  // A refresh token works once. Two requests, or two tabs, that expire together
  // must share one refresh, or the server treats the second as theft and ends
  // the login. A lost connection never signs anybody out; only a refusal does.
  let refreshing = null;
  function refresh(staleToken) {
    return refreshing ??= (async () => {
      const go = async () => {
        const stored = read();
        if (stored?.access_token && stored.access_token !== staleToken) { session = stored; return; }
        const token = (stored ?? session)?.refresh_token;
        if (!token) { keep(null); throw new LoginRejected(); }
        try { await auth("/auth/v1/token?grant_type=refresh_token", { refresh_token: token }); }
        catch (e) {
          if (e instanceof Unreachable) throw e;
          keep(null); throw new LoginRejected();
        }
      };
      return globalThis.navigator?.locks ? navigator.locks.request("hours.refresh", go) : go();
    })().finally(() => { refreshing = null; });
  }

  async function call(path, init = {}, retry = true) {
    const token = session?.access_token;
    if (!token) throw new LoginRejected();
    const res = await reach(path, { ...init, headers: {
      apikey: anonKey, Authorization: `Bearer ${token}`, "Content-Type": "application/json", ...init.headers } });
    if (res.status === 401 && retry) { await refresh(token); return call(path, init, false); }
    if (res.status === 401) { keep(null); throw new LoginRejected(); }
    if (!res.ok) {
      const text = await res.text();
      if (res.status === 404 && text.includes("PGRST205")) throw new NeedsTable();
      throw new Error(`${res.status}: ${text.slice(0, 200)}`);
    }
    return res.status === 204 ? null : res.json().catch(() => null);
  }

  return {
    get user() { return session?.user ?? null; },
    get token() { return session?.access_token ?? null; },
    liveURL: `${base.replace(/^http/, "ws")}/realtime/v1/websocket?apikey=${encodeURIComponent(anonKey)}&vsn=1.0.0`,
    rpc: (name, args = {}) => call(`/rest/v1/rpc/${name}`, { method: "POST", body: JSON.stringify(args) }),
    signIn: (email, password) => auth("/auth/v1/token?grant_type=password", { email, password }),
    signUp: (email, password) => auth("/auth/v1/signup", { email, password }),
    signOut: () => keep(null),
    setPassword: (password) => call("/auth/v1/user", { method: "PUT", body: JSON.stringify({ password }) }),
    isMember: async () => (await call("/rest/v1/members?select=user_id"))?.length > 0,
    redeem: async (code) => (await call("/rest/v1/rpc/redeem_invite",
      { method: "POST", body: JSON.stringify({ p_code: code }) })) === true,

    /** Everything numbered after `rev`. All pages before returning: a day can
     *  be numbered lower than the employer it belongs to. */
    async pull(rev) {
      const out = [];
      for (let last = rev; ;) {
        const page = await call(`/rest/v1/records?select=kind,id,data,deleted_at,updated_at,rev&rev=gt.${last}&order=rev.asc&limit=1000`);
        out.push(...page);
        if (page.length < 1000) return out;
        last = page.at(-1).rev;
      }
    },
    /** One request: every row is stored, or none is. */
    push: (rows) => call("/rest/v1/records?on_conflict=user_id,kind,id", {
      method: "POST", headers: { Prefer: "resolution=merge-duplicates,return=representation" },
      body: JSON.stringify(rows.map((r) => ({ user_id: session.user.id, kind: r.kind, id: r.id,
        data: r.data ?? {}, deleted_at: r.deleted_at ?? null }))),
    }),
  };
}
