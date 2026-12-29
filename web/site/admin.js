// The admin page. Loaded only for admins, but that is tidiness, not security:
// the database checks every one of these requests itself.

const when = (iso) => {
  if (!iso) return "never";
  const min = (Date.now() - new Date(iso)) / 60000;
  if (min < 2) return "just now"; if (min < 60) return `${Math.round(min)} min ago`; if (min < 1440) return `${Math.round(min / 60)} h ago`;
  return new Date(iso).toLocaleDateString("en-CA", { month: "short", day: "numeric", year: "numeric" });
};

export function createAdmin({ api, box, esc, toast }) {
  let data = null, find = "", failed = "";
  const me = () => api.user.id, owner = () => data.people.find((p) => p.id === me())?.role === "owner";
  const ROLE = { owner: "Owner", admin: "Admin", member: "Member" };

  function person(p) {
    const mine = p.id === me(), locked = mine || p.role === "owner" || (p.role === "admin" && !owner());
    return `<li data-id="${esc(p.id)}"><div class="who2"><b>${esc(p.name || p.email)}</b>${p.name ? `<span>${esc(p.email)}</span>` : ""}
      <span>Last active ${esc(when(p.seen))}</span></div>
      <span class="tag" data-r="${p.access ? esc(p.role) : "off"}">${p.access ? ROLE[p.role] : "No access"}${mine ? ", you" : ""}</span>
      <div class="does">${locked ? "" : `${owner() && p.access ? `<button class="line" data-a="role">${p.role === "admin" ? "Remove admin" : "Make admin"}</button>` : ""}
        <button class="line" data-a="access">${p.access ? "Remove access" : "Give access"}</button>`}</div></li>`;
  }
  function draw() {
    const head = `<header><h2>Admin</h2><button class="solid" data-a="close">Done</button></header>`;
    if (!data) { box.innerHTML = head + `<p class="note">${failed ? `${esc(failed)} <button class="line" data-a="again">Try again</button>` : "Loading everyone"}</p>`; return; }
    const q = find.trim().toLowerCase(), people = data.people.filter((p) => !q || `${p.name} ${p.email}`.toLowerCase().includes(q));
    const on = data.people.filter((p) => p.access).length;
    box.innerHTML = `${head}
      <div class="cols"><section><div class="find"><h3>${on} with access${data.people.length > on ? `, ${data.people.length - on} without` : ""}</h3>
        <input type="search" id="findPerson" placeholder="Find a person" aria-label="Find a person" value="${esc(find)}"></div>
        <ul class="people">${people.map(person).join("") || `<li>Nobody matches that.</li>`}</ul></section>
      <section><h3>Invite codes</h3>
        <form id="newCode"><label>Who is it for<input name="label" maxlength="80" placeholder="Front desk staff"></label><label>Uses<input name="max" type="number" min="1" max="1000" value="1" required></label><button class="solid">Make a code</button></form>
        <ul class="codes">${data.codes.map((c) => `<li data-code="${esc(c.code)}" class="${c.active ? "" : "dead"}"><div class="who2"><b>${esc(c.code)}</b><span>${esc(c.label || "No label")}</span><span>${c.uses} used${c.max ? ` of ${c.max}` : ", no limit"}</span></div>
          <div class="does">${c.active ? `<button class="line" data-a="copy">Copy</button>` : ""}<button class="line" data-a="code">${c.active ? "Turn off" : "Turn on"}</button></div></li>`).join("") || "<li>No codes yet.</li>"}</ul>
        <h3>Recent admin changes</h3>
        <ul class="log">${data.log.map((l) => `<li>${esc(l.action)}<span>${esc(l.actor)}, ${esc(when(l.at))}</span></li>`).join("") || "<li>None yet.</li>"}</ul></section></div>`;
  }
  async function load() {
    try { data = await api.rpc("admin_overview"); failed = ""; }
    catch (e) { failed = data ? "" : "Can't load this right now."; console.error("admin", e); if (data) toast("Can't refresh the list right now."); }
    draw();
  }
  async function act(fn, args, done) {
    try { await api.rpc(fn, args); await load(); toast(done); }
    catch (e) { toast(/cannot change|does not have|between 1/.exec(e.message) ? e.message.replace(/^.*"message":"([^"]+)".*$/, "$1") : "That didn't work. Nothing was changed."); }
  }

  box.addEventListener("click", async (e) => {
    const b = e.target.closest("[data-a]"), a = b?.dataset.a; if (!a) return;
    const p = data?.people.find((x) => x.id === b.closest("li")?.dataset.id), c = data?.codes.find((x) => x.code === b.closest("li")?.dataset.code);
    if (a === "close") return box.close();
    if (a === "again") { failed = ""; draw(); return load(); }
    if (a === "copy") { try { await navigator.clipboard.writeText(c.code); toast("Code copied."); } catch { toast(c.code); } return; }
    if (a === "access" && p.access && !confirm(`Remove access for ${p.email}? They stop syncing and can't get in. Their hours are kept, and you can give access back.`)) return;
    if (a === "role" && p.role !== "admin" && !confirm(`Make ${p.email} an admin? They can give and remove access and make invite codes.`)) return;
    b.disabled = true;
    if (a === "access") await act("admin_set_access", { p_user: p.id, p_on: !p.access }, p.access ? "Access removed." : "Access given.");
    if (a === "role") await act("admin_set_role", { p_user: p.id, p_role: p.role === "admin" ? "member" : "admin" }, p.role === "admin" ? "No longer an admin." : "Now an admin.");
    if (a === "code") await act("admin_set_code", { p_code: c.code, p_on: !c.active }, c.active ? "Code turned off." : "Code turned on.");
    b.disabled = false;
  });
  box.addEventListener("submit", async (e) => {
    e.preventDefault(); const f = new FormData(e.target);
    await act("admin_add_code", { p_label: f.get("label"), p_max: Number(f.get("max")) }, "Code made. It's at the top of the list.");
  });
  box.addEventListener("input", (e) => {
    if (e.target.id !== "findPerson") return;
    find = e.target.value; const at = e.target.selectionStart; draw(); const i = box.querySelector("#findPerson"); i.focus(); i.setSelectionRange(at, at);
  });
  return { open() { draw(); box.showModal(); return load(); } };
}
