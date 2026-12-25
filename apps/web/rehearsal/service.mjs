import { randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";

function check(ok, message = "Invalid request", status = 400) {
  if (!ok) throw Object.assign(new Error(message), { status });
}
const integer = (v, min, max) =>
  Number.isSafeInteger(v) && v >= min && v <= max;
const label = (v) =>
  typeof v === "string" &&
  v === v.trim() &&
  v.length > 0 &&
  v.length <= 60 &&
  !/[\x00-\x1F]/.test(v);
const initial = () => ({
  revision: 1,
  menu: [
    {
      id: "nasi",
      category: "Mains",
      name: "Nasi Lemak Ayam",
      price: 1200,
      discount: 0,
      active: true,
      limit: 1,
      modifiers: [{ name: "Extra Ayam", price: 300, active: true }],
    },
    {
      id: "teh",
      category: "Drinks",
      name: "Teh Ais",
      price: 500,
      discount: 0,
      active: true,
      limit: 0,
      modifiers: [],
    },
    {
      id: "cendol",
      category: "Dessert",
      name: "Cendol",
      price: 1000,
      discount: 0,
      active: true,
      limit: 0,
      modifiers: [],
    },
  ],
  sessions: {},
  tickets: [],
  drawer: [],
});
function item(d) {
  check(
    label(d.name) &&
      label(d.category) &&
      integer(d.price, 1, 1000000) &&
      integer(d.discount, 0, d.price - 1) &&
      typeof d.active === "boolean" &&
      Array.isArray(d.modifiers) &&
      d.modifiers.length <= 8 &&
      integer(d.limit, 0, d.modifiers.length),
  );
  const modifiers = d.modifiers.map((m) => {
    check(
      m &&
        label(m.name) &&
        integer(m.price, 0, 100000) &&
        typeof m.active === "boolean",
    );
    return { name: m.name, price: m.price, active: m.active };
  });
  check(
    new Set(modifiers.map((m) => m.name.toLowerCase())).size ===
      modifiers.length,
  );
  return {
    name: d.name,
    category: d.category,
    price: d.price,
    discount: d.discount,
    active: d.active,
    limit: d.limit,
    modifiers,
  };
}
function quote(s, d) {
  check(d.revision === s.revision, "Menu changed. Review the new prices.", 409);
  check(Array.isArray(d.lines) && d.lines.length >= 1 && d.lines.length <= 20);
  const lines = d.lines.map((line) => {
    check(line && integer(line.quantity, 1, 20) && Array.isArray(line.options));
    const p = s.menu.find((p) => p.id === line.id);
    check(p?.active, "Item unavailable", 409);
    const selected = new Set(line.options);
    check(selected.size === line.options.length && selected.size <= p.limit);
    const extras = line.options.map((i) => {
      check(integer(i, 0, p.modifiers.length - 1) && p.modifiers[i].active);
      return p.modifiers[i];
    });
    const unit = p.price - p.discount + extras.reduce((n, m) => n + m.price, 0);
    return {
      id: p.id,
      name: p.name,
      base: p.price,
      discount: p.discount,
      quantity: line.quantity,
      extras,
      unit,
    };
  });
  return {
    revision: s.revision,
    lines,
    total: lines.reduce((n, l) => n + l.quantity * l.unit, 0),
  };
}

// One transaction per command. The database is private to a disposable rehearsal.
export function shop(path = ":memory:", now = Date.now) {
  const db = new DatabaseSync(path);
  db.exec(
    "CREATE TABLE IF NOT EXISTS rehearsal(id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL)",
  );
  db.prepare("INSERT OR IGNORE INTO rehearsal VALUES(1,?)").run(
    JSON.stringify(initial()),
  );
  function command(staff, token, d) {
    check(d && typeof d.action === "string");
    db.exec("BEGIN IMMEDIATE");
    try {
      const s = JSON.parse(db.prepare("SELECT data FROM rehearsal").get().data);
      const result = apply(s, staff, token, d);
      if (!["view", "quote"].includes(d.action))
        db.prepare("UPDATE rehearsal SET data=?").run(JSON.stringify(s));
      db.exec("COMMIT");
      return result;
    } catch (e) {
      db.exec("ROLLBACK");
      throw e;
    }
  }
  return { command, close: () => db.close() };
  function apply(s, staff, token, d) {
    const time = now();
    if (staff) {
      if (d.action === "view") return { ...s, time };
      if (d.action === "review") {
        const prior = s.drawer.at(-1);
        check(
          (prior?.revision ?? 0) === d.revision,
          "Review changed. Refresh first.",
          409,
        );
        check(
          label(d.reason) && d.reason.length >= 8,
          "Enter a reason of 8–60 characters.",
        );
        const expected = 20000; // standalone opening float, no paid orders
        const recount = prior?.state !== "Balanced";
        check(recount ? integer(d.count, 0, 1000000) : d.count === null);
        const state = !recount
          ? "Reopened"
          : d.count === expected
            ? "Balanced"
            : "Hold";
        const entry = {
          state,
          revision: d.revision + 1,
          expected,
          count: d.count,
          reason: d.reason,
          time,
        };
        s.drawer.push(entry);
        return entry;
      }
      if (d.action === "save") {
        check(
          d.revision === s.revision,
          "Another editor saved changes. Reload the menu.",
          409,
        );
        const p = item(d);
        if (d.id) {
          const i = s.menu.findIndex((v) => v.id === d.id);
          check(i >= 0);
          s.menu[i] = { id: d.id, ...p };
        } else {
          check(s.menu.length < 60);
          s.menu.push({ id: randomUUID(), ...p });
        }
        return { revision: ++s.revision };
      }
      if (["assign", "close"].includes(d.action)) {
        check(integer(d.table, 1, 12));
        const old = s.sessions[d.table];
        check(
          (old?.token ?? null) === d.previous,
          "Table changed. Refresh first.",
          409,
        );
        if (d.action === "close") {
          check(old);
          delete s.sessions[d.table];
          return { closed: true };
        }
        return (s.sessions[d.table] = {
          table: d.table,
          token: randomUUID(),
          expires: time + 3600000,
        });
      }
      check(d.action === "advance");
      const t = s.tickets.find((v) => v.number === d.number);
      check(
        t && t.stage === d.stage && t.stage !== "Ready",
        "Ticket changed. Refresh first.",
        409,
      );
      t.stage = t.stage === "Received" ? "Preparing" : "Ready";
      return { stage: t.stage };
    }
    const party = Object.values(s.sessions).find(
      (v) => v.token === token && time < v.expires,
    );
    check(party, "Table session ended. Ask for a new code.", 403);
    const tickets = s.tickets
      .filter((t) => t.party === token)
      .map(({ party, key, request, ...t }) => t);
    if (d.action === "view")
      return {
        table: party.table,
        revision: s.revision,
        menu: s.menu,
        tickets,
      };
    check(["quote", "submit"].includes(d.action), "Staff access required", 403);
    if (d.action === "quote") return quote(s, d);
    check(typeof d.key === "string" && /^[a-f0-9-]{36}$/.test(d.key));
    const request = JSON.stringify([d.revision, d.lines, d.total]);
    const prior = s.tickets.find((t) => t.party === token && t.key === d.key);
    if (prior) {
      check(
        prior.request === request,
        "This order reference is already in use.",
        409,
      );
      return { number: prior.number };
    }
    const priced = quote(s, d);
    check(priced.total === d.total, "Review the current total.", 409);
    const number = s.tickets.length + 1;
    s.tickets.push({
      ...priced,
      number,
      party: token,
      table: party.table,
      key: d.key,
      request,
      stage: "Received",
      payment: "Unpaid",
      created: time,
    });
    return { number };
  }
}
