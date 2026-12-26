const $ = (s) => document.querySelector(s);
const root = $("section"),
  notice = $("#notice");
const hash = new URLSearchParams(location.hash.slice(1));
if (hash.has("staff") || hash.has("guest")) {
  sessionStorage.setItem("preview", location.hash);
  history.replaceState(null, "", "/");
}
const auth = new URLSearchParams(
  (sessionStorage.getItem("preview") || "").slice(1),
);
const staff = auth.has("staff"),
  token = auth.get("staff") || auth.get("guest");
const money = (n) => "RM" + (n / 100).toFixed(2);
const esc = (s) =>
  String(s)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
const button = (a, label, cls = "") =>
  '<button type="button" data-action="' +
  a +
  '" class="' +
  cls +
  '">' +
  label +
  "</button>";
const tabs = staff
  ? ["Tables", "Menu", "Kitchen", "Bills", "Drawer"]
  : ["Order", "My tickets"];
let tab = tabs[0],
  state,
  table = 5,
  draft,
  pending,
  busy = false,
  serial = 0;
const pendingKey = "pending-" + token;
async function api(action, data = {}) {
  const r = await fetch("/preview", {
    method: "POST",
    headers: { "content-type": "application/json", "x-preview": token || "" },
    body: JSON.stringify({ ...data, action }),
    signal: AbortSignal.timeout(6000),
  });
  const body = await r.json();
  if (!r.ok) throw Object.assign(Error(body.error), { status: r.status });
  return body;
}
function ticket(t) {
  return (
    '<article><span class="tag">' + (t.payment??"Unpaid")+" · " +
    t.stage +
    "</span><h2>Table " +
    t.table +
    " · #" +
    t.number +
    "</h2>" +
    t.lines
      .map(
        (l) =>
          "<div>" +
          l.quantity +
          " × " +
          esc(l.name) +
          l.extras.map((m) => "<br>+ " + esc(m.name)).join("") +
          "</div>",
      )
      .join("") +
    "<strong>" +
    money(t.total) +
    "</strong>" +
    (staff && t.stage !== "Ready"
      ? button(
          "advance:" + t.number,
          t.stage === "Received" ? "Start preparing" : "Mark ready",
          "primary",
        )
      : "") +
    "</article>"
  );
}
function editor(p) {
  draft = p;
  const field = (k, l, v, type = "text") =>
    "<label>" +
    l +
    '<input name="' +
    k +
    '" type="' +
    type +
    '" value="' +
    esc(v) +
    '" required></label>';
  const active = (k, v) =>
    '<label><input name="' +
    k +
    '" type="checkbox" ' +
    (v ? "checked" : "") +
    "> Available</label>";
  root.innerHTML =
    "<h1>" +
    (p.id ? "Edit item" : "New item") +
    "</h1><form>" +
    field("name", "Item", p.name) +
    field("category", "Category", p.category) +
    '<div class="row">' +
    field("price", "Price (sen)", p.price, "number") +
    field("discount", "Discount (sen)", p.discount, "number") +
    "</div>" +
    active("active", p.active) +
    "<h2>Extras</h2>" +
    field("limit", "Maximum selections", p.limit, "number") +
    p.modifiers
      .map(
        (m, i) =>
          "<fieldset>" +
          field("m" + i, "Extra", m.name) +
          field("p" + i, "Price (sen)", m.price, "number") +
          active("a" + i, m.active) +
          button("remove:" + i, "Remove") +
          "</fieldset>",
      )
      .join("") +
    button("extra", "Add extra") +
    "<hr>" +
    button("save", "Save to sandbox", "primary") +
    button("Menu", "Cancel") +
    "</form>";
  $("form").onsubmit = (e) => e.preventDefault();
}
function readDraft() {
  const f = new FormData($("form")),
    get = (k) => f.get(k);
  return {
    ...draft,
    name: get("name"),
    category: get("category"),
    price: +get("price"),
    discount: +get("discount"),
    limit: +get("limit"),
    active: f.has("active"),
    modifiers: draft.modifiers.map((_, i) => ({
      name: get("m" + i),
      price: +get("p" + i),
      active: f.has("a" + i),
    })),
  };
}
function render() {
  $("nav").innerHTML =
    tabs.map((t) => button(t, t, t === tab ? "selected" : "")).join("") +
    button("refresh", "Refresh");
  if(tab==="Bills"){
    root.innerHTML="<h1>Table bills</h1><aside>Practice only · no cash collected</aside>"+
      state.bills.map(b=>"<article><h2>Table "+b.table+"</h2>Tickets #"+b.numbers.join(", #")+
        button("settle:"+b.bill,"Simulate "+money(b.total),"primary")+"</article>").join("")+
      state.payments.map(p=>"<article><h2>Simulated "+money(p.total)+"</h2>"+
        p.allocations.map(l=>"<p>Ticket #"+l.number+" · "+money(l.amount)+"<br><small>"+esc(l.receipt)+"</small></p>").join("")+"</article>").join("")
    return
  }
  if (tab === "Drawer") {
    const last = state.drawer.at(-1);
    const reopen = last?.state === "Balanced";
    root.innerHTML =
      "<h1>Drawer review</h1><aside>Practice float · RM200.00 · No paid sales. This exercise cannot resume service.</aside>" +
      "<form><h2>" +
      (last?.state ?? "Count the drawer") +
      "</h2>" +
      (reopen
        ? ""
        : '<label>Counted cash (sen)<input name="count" type="number" min="0" max="1000000" required></label>') +
      '<label>Reason<input name="reason" minlength="8" maxlength="60" required></label>' +
      button(
        "review",
        reopen ? "Reopen review" : last ? "Record recount" : "Record count",
        "primary",
      ) +
      "</form>" +
      "<h2>Review history</h2>" +
      state.drawer
        .slice()
        .reverse()
        .map(
          (e) =>
            "<article><strong>#" +
            e.revision +
            " · " +
            e.state +
            (e.count === null
              ? ""
              : " · Count " +
                money(e.count) +
                " · Variance " +
                money(e.count - e.expected)) +
            "</strong>" +
            esc(e.reason) +
            " · " +
            new Date(e.time).toLocaleString() +
            "</article>",
        )
        .join("");
    $("form").onsubmit = (e) => e.preventDefault();
    return;
  }
  if (tab === "Tables") {
    const s = state.sessions[table],
      live = s && s.expires > state.time;
    root.innerHTML =
      '<h1>Table service</h1><div class="grid"><article><h2>Table ' +
      table +
      '</h2><select aria-label="Choose table">' +
      Array.from(
        { length: 12 },
        (_, i) =>
          "<option " +
          (i + 1 === table ? "selected" : "") +
          ' value="' +
          (i + 1) +
          '">Table ' +
          (i + 1) +
          "</option>",
      ).join("") +
      "</select><p>" +
      (live
        ? "Assigned until " + new Date(s.expires).toLocaleTimeString()
        : "No active party") +
      "</p>" +
      button("assign", live ? "Rotate code" : "Assign table", "primary") +
      (s ? button("close", "End session") : "") +
      '<p>Ending a session removes guest access. Unpaid tickets stay in the kitchen.</p></article><article id="qr"><h2>Guest access</h2>Local preview only</article></div>';
    return;
  }
  if (tab === "Kitchen" || tab === "My tickets") {
    root.innerHTML =
      "<h1>" +
      tab +
      '</h1><p>Updates every 3 seconds</p><div class="grid">' +
      (state.tickets.slice().reverse().map(ticket).join("") ||
        "No orders yet.") +
      "</div>";
    return;
  }
  if (pending) {
    root.innerHTML =
      "<h1>Confirm order</h1>" +
      ticket({
        ...pending.quote,
        number: "Preview",
        stage: "Review",
        table: state.table,
      }) +
      "<aside>" +
      (pending.sent
        ? "Reply uncertain. Retry this same order only."
        : "Check your items and total before sending.") +
      "</aside>" +
      button(
        "submit",
        pending.sent ? "Retry same order" : "Send to kitchen",
        "primary",
      ) +
      (pending.sent ? "" : button("back", "Change selection"));
    return;
  }
  const groups = [...new Set(state.menu.map((p) => p.category))];
  root.innerHTML =
    "<h1>" +
    (staff ? "Menu editor" : "Table " + state.table) +
    '</h1><div class="row"><p>Menu version ' +
    state.revision +
    "</p>" +
    (staff ? button("new", "New item", "primary") : "") +
    "</div>" +
    groups
      .map(
        (c) =>
          "<h2>" +
          esc(c) +
          '</h2><div class="grid">' +
          state.menu
            .filter((p) => p.category === c)
            .map(
              (p) =>
                '<article data-id="' +
                p.id +
                '"><h2>' +
                esc(p.name) +
                '</h2><div class="price">' +
                money(p.price - p.discount) +
                (p.discount ? " <del>" + money(p.price) + "</del>" : "") +
                "</div>" +
                (p.active ? "" : '<span class="tag">Sold out</span>') +
                (staff
                  ? button("edit:" + p.id, "Edit")
                  : p.active
                    ? '<label>Quantity<input type="number" min="0" max="20" value="0"></label>' +
                      (p.modifiers.length
                        ? "<small>Choose up to " + p.limit + "</small>"
                        : "") +
                      p.modifiers
                        .map(
                          (m, i) =>
                            '<label><input type="checkbox" value="' +
                            i +
                            '" ' +
                            (m.active ? "" : "disabled") +
                            "> " +
                            esc(m.name) +
                            " + " +
                            money(m.price) +
                            "</label>",
                        )
                        .join("")
                    : "") +
                "</article>",
            )
            .join("") +
          "</div><br>",
      )
      .join("") +
    (staff ? "" : button("quote", "Review order", "primary"));
}
const settlementKey = "table-settlement";
function verifySettlement(paid, {key,bill}) {
  if (!paid || paid.key!==key || paid.bill!==bill.bill || paid.total!==bill.total ||
      !Array.isArray(paid.allocations) || paid.allocations.length!==bill.numbers.length ||
      paid.allocations.some((l,i)=>l.number!==bill.numbers[i] || l.amount!==bill.amounts[i] ||
        !Number.isSafeInteger(l.amount) || l.amount<=0 ||
        typeof l.receipt!=="string" || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(l.receipt)) ||
      new Set(paid.allocations.map(l=>l.receipt)).size!==bill.numbers.length ||
      paid.allocations.reduce((sum,l)=>sum+l.amount,0)!==bill.total)
    throw Error("Unverified allocation. Refresh bills before retrying.");
}
async function load() {
  const id = ++serial;
  const data = await api(tab==="Bills"?"bills":tab==="Kitchen"?"kitchen":"view");
  if (id !== serial) return;
  if(tab==="Tables"&&!data.drawer&&staff&&tabs.includes("Drawer"))tabs.splice(tabs.indexOf("Drawer"),1)
  if(tab==="Bills" && sessionStorage.getItem(settlementKey)!==null){
    root.replaceChildren();
    const saved=JSON.parse(sessionStorage.getItem(settlementKey));
    const paid=data.payments.find(p=>p.key===saved.key);
    if(paid){
      verifySettlement(paid,saved);
      sessionStorage.removeItem(settlementKey);
      notice.textContent="Recovered verified settlement";
    }else if(data.bills.some(b=>JSON.stringify(b)===JSON.stringify(saved.bill))){
      data.bills=[saved.bill];
      notice.textContent="Unconfirmed settlement. Retry the original bill only.";
    }else throw Error("Settlement unresolved. Check receipts with a manager.");
  }
  state = data;
  render();
  if (tab === "Tables" && state.sessions[table]?.expires > state.time) {
    const qr = await api("qr", { table });
    if (id === serial)
      $("#qr").innerHTML =
        '<img alt="Table ' +
        table +
        ' QR" src="' +
        qr.image +
        '"><a target="_blank" rel="noopener" href="' +
        qr.link +
        '">Open guest menu</a><p>Loopback only · use this computer</p>';
  }
}
async function act(action) {
  const [a, k] = action.split(":");
  if (tabs.includes(a)) tab = a;
  if (a === "assign" || a === "close")
    await api(a, { table, generation:state.generations[table]??0, previous: state.sessions[table]?.token ?? null });
  if(a==="settle"){
    const bill=state.bills.find(b=>b.bill===k)
    const saved=JSON.parse(sessionStorage.getItem(settlementKey)??"null")??{key:crypto.randomUUID(),bill};
    if(!bill || JSON.stringify(saved.bill)!==JSON.stringify(bill))
      throw Error("Check the pending settlement first.");
    sessionStorage.setItem(settlementKey,JSON.stringify(saved));
    const paid=await api("settle",{...bill,key:saved.key});
    verifySettlement(paid,saved);
    sessionStorage.removeItem(settlementKey);
  }
  if (a === "review") {
    if (!$("form").reportValidity()) return;
    const data = new FormData($("form"));
    await api(a, {
      revision: state.drawer.length,
      count: data.has("count") ? Number(data.get("count")) : null,
      reason: data.get("reason"),
    });
  }
  if (a === "new")
    return editor({
      name: "",
      category: "Mains",
      price: 0,
      discount: 0,
      limit: 0,
      active: true,
      modifiers: [],
    });
  if (a === "edit") return editor(state.menu.find((p) => p.id === k));
  if (a === "extra" || a === "remove") {
    const d = readDraft();
    if (a === "extra") d.modifiers.push({ name: "", price: 0, active: true });
    else d.modifiers.splice(+k, 1);
    return editor(d);
  }
  if (a === "save") {
    if (!$("form").reportValidity()) return;
    await api("save", { ...readDraft(), revision: state.revision });
  }
  if (a === "advance")
    await api(a, {
      number: +k,
      stage: state.tickets.find((t) => t.number === +k).stage,
    });
  if (a === "quote") {
    const lines = [...document.querySelectorAll("[data-id]")]
      .map((el) => ({
        id: el.dataset.id,
        quantity: Number(el.querySelector("[type=number]")?.value || 0),
        options: [...el.querySelectorAll(":checked")].map((n) => +n.value),
      }))
      .filter((l) => l.quantity);
    if (!lines.length) throw Error("Choose a quantity first.");
    const quote = await api("quote", { revision: state.revision, lines });
    pending = {
      revision: state.revision,
      lines,
      total: quote.total,
      key: crypto.randomUUID(),
      quote,
    };
    return render();
  }
  if (a === "back") pending = null;
  if (a === "submit") {
    pending.sent = true;
    sessionStorage.setItem(pendingKey, JSON.stringify(pending));
    render();
    try {
      const answer=await api("submit", pending);
      if(answer.key!==pending.key||answer.total!==pending.total||!Number.isSafeInteger(answer.number)||answer.number<1)
        throw Error("Unverified ticket. Retry this same order.");
    } catch (e) {
      if (e.status === 409 && e.message==="Menu changed. Review the new prices.") {
        sessionStorage.removeItem(pendingKey);
        pending = null;
        await load();
      }
      throw e;
    }
    sessionStorage.removeItem(pendingKey);
    pending = null;
    tab = "My tickets";
  }
  await load();
}
async function run(a) {
  if (busy) return;
  busy = true;
  // Render can replace the buttons before QR generation finishes.
  // Keep both current and replacement controls unavailable until settled.
  $("main").inert = true;
  $("main").setAttribute("aria-busy", "true");
  notice.textContent = "";
  try {
    await act(a);
  } catch (e) {
    notice.textContent = e.message;
    if (e.status === 403 || e.status === 401) {
      root.replaceChildren();
      $("nav").replaceChildren();
    }
  } finally {
    $("main").inert = false;
    $("main").removeAttribute("aria-busy");
    busy = false;
  }
}
document.onclick = (e) => {
  if (e.target.dataset.action) void run(e.target.dataset.action);
};
document.onchange = (e) => {
  if (e.target.tagName === "SELECT") {
    if (busy) {
      e.target.value = table;
      return;
    }
    table = +e.target.value;
    void run("refresh");
  }
};
if (!staff) pending = JSON.parse(sessionStorage.getItem(pendingKey) || "null");
await run("refresh");
setInterval(() => {
  if (tab === "Kitchen" || tab === "My tickets") void run("refresh");
}, 3000);
