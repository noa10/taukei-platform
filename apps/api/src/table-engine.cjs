const { randomUUID } = require("node:crypto");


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
  generations: {},
  tickets: [],
  payments: [],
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

  function apply(s, staff, token, d, now=Date.now, actor="practice") {
    const time = now();
    if (staff) {
      if(d.action==="kitchen")return {tickets:s.tickets.map(({number,table,stage,lines,payment,total})=>({number,table,stage,lines,payment,total}))}
      if(d.action==="bills")return {bills:bills(s),payments:s.payments.filter(p=>p.actor===actor)}
      if(d.action==="settle"){
        check(typeof d.key==="string"&&/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(d.key))
        const previous=s.payments.find(p=>p.key===d.key)
        const request=JSON.stringify([d.bill,d.numbers,d.total,d.amounts])
        if(previous){
          check(previous.actor===actor&&previous.request===request,"Reference conflict",409)
          return previous
        }
        const bill=bills(s).find(b=>b.bill===d.bill)
        check(bill&&JSON.stringify(bill.amounts)===JSON.stringify(d.amounts)&&bill.total===d.total&&JSON.stringify(bill.numbers)===JSON.stringify(d.numbers),
          "Bill changed. Confirm again.",409)
        const allocations=s.tickets.filter(t=>t.bill===bill.bill&&t.payment==="Unpaid").map(t=>{
          t.payment="Simulated"
          t.receipt=randomUUID()
          return {number:t.number,amount:t.total,receipt:t.receipt}
        })
        const payment={key:d.key,actor,request,bill:bill.bill,total:bill.total,allocations}
        s.payments.push(payment)
        return payment
      }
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
        const generation=s.generations[d.table]??0
        check((d.generation??0)===generation,"Table changed. Refresh first.",409)
        s.generations[d.table]=generation+1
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
          bill: randomUUID(),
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
      return { number: prior.number,key:d.key,total:prior.total };
    }
    const priced = quote(s, d);
    check(priced.total === d.total, "Review the current total.", 409);
    const number = s.tickets.length + 1;
    s.tickets.push({
      ...priced,
      number,
      party: token,
      bill: party.bill,
      table: party.table,
      key: d.key,
      request,
      stage: "Received",
      payment: "Unpaid",
      created: time,
    });
    return { number,key:d.key,total:priced.total };
  }

function bills(s){
 const byParty=new Map()
 for(const t of s.tickets){
   if(t.payment!=="Unpaid")continue
   if(!byParty.has(t.bill))byParty.set(t.bill,{bill:t.bill,table:t.table,numbers:[],amounts:[],total:0})
   const b=byParty.get(t.bill)
   b.numbers.push(t.number)
   b.amounts.push(t.total)
   b.total+=t.total
 }
 return [...byParty.values()]
}
module.exports={initial,apply,check}
