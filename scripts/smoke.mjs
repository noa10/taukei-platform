import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHmac, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";
import { parseEnv } from "node:util";

const run = (site,...args) => execFileSync(process.execPath, ["scripts/site.mjs",site,...args], {encoding:"utf8"}).trim();
const sql = (site,query) => run(site,"exec","-T","db","psql","-XqAt","-v","ON_ERROR_STOP=1","-U","postgres","-d","taukei","-c",query);
const envFor = (site) => parseEnv(readFileSync(`.runtime/${site}.env`, "utf8"));
const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const tokenFor = (site, sub, {header, payload} = {}) => {
  const now = Math.floor(Date.now()/1000);
  const data = encode(header ?? {alg:"HS256",typ:"JWT"})+"."+encode({
    sub, iss:"taukei-local-auth", aud:"taukei-api", sv:1, iat:now, exp:now+3600, ...payload
  });
  return data+"."+createHmac("sha256", envFor(site).JWT_KEY).update(data).digest("base64url");
};
const checkoutId = randomUUID();
const key = randomUUID();
const body = {
  checkoutId, shiftId:"shift-synthetic-001",
  items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
  payment:{method:"cash",tenderedSen:2000}
};
const tokens = {a:run("a","token"),b:run("b","token")};
const results = [];
const createdOrders = {a:[],b:[]};
for (const site of ["a","b"]) {
  const url = `http://127.0.0.1:${site==="a"?3101:3102}/api/v1`;
  const ready = await (await fetch(`${url}/health/ready`)).json();
  assert.equal(ready.installationId,site);
  sql(site,`INSERT INTO staff (id, display_name, role, active) VALUES
    ('staff-owner-test','Synthetic Owner Test','owner',true),
    ('staff-owner-inactive-test','Synthetic Inactive Owner Test','owner',false),
    ('staff-cashier-b-test','Synthetic Cashier B Test','cashier',true)
    ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, active=EXCLUDED.active, session_version=1`);
  const headers = {authorization:`Bearer ${tokens[site]}`};
  const lookup = () => fetch(`${url}/checkouts/${checkoutId}`,{headers});
  const fetchCheckout = (auth, id=checkoutId) => fetch(`${url}/checkouts/${id}`,{
    headers:{authorization:`Bearer ${auth}`}
  });
  const post = (payload=body,id=key) => fetch(`${url}/sales`,{
    method:"POST",headers:{...headers,"Content-Type":"application/json","Idempotency-Key":id},
    body:JSON.stringify(payload)
  });
  assert.equal((await lookup()).status,404);
  assert.equal((await fetch(`${url}/checkouts/${checkoutId}`,{
    headers:{authorization:`Bearer ${tokens[site==="a"?"b":"a"]}`}
  })).status,401);
  assert.equal((await post({...body,payment:undefined})).status,400);
  const invalid = await post({...body,items:[{...body.items[0],modifierIds:null}]});
  assert.equal(invalid.status,400);
  const problem = await invalid.json();
  assert.equal(problem.code,"VALIDATION_ERROR");
  assert.equal(problem.statusCode,400);
  assert.match(problem.message,/modifierIds/);
  assert.equal((await lookup()).status,404);
  assert.equal(sql(site,`SELECT count(*) FROM payments WHERE checkout_id='${checkoutId}'`),"0");
  for (const modifierIds of [undefined,[]]) {
    const plain = await post({...body,checkoutId:randomUUID(),items:[{...body.items[0],modifierIds}]},randomUUID());
    assert.equal(plain.status,201);
    const plainSale = await plain.json();
    assert.equal(plainSale.totalSen,1200);
    createdOrders[site].push(plainSale.orderId);
  }
  const replies = await Promise.all([post(),post()]);
  const sale = await replies[0].json();
  assert.deepEqual(replies.map(reply=>reply.status),[201,201],JSON.stringify(sale));
  assert.deepEqual(await replies[1].json(),sale);
  assert.equal(sale.totalSen,1500);
  assert.equal(sale.changeSen,500);
  assert.equal((await lookup()).status,200);
  assert.deepEqual(await (await lookup()).json(),sale);
  const managerRead = await fetchCheckout(tokenFor(site,"staff-manager-a"));
  assert.equal(managerRead.status,200);
  assert.deepEqual(await managerRead.json(),sale);
  const ownerRead = await fetchCheckout(tokenFor(site,"staff-owner-test"));
  assert.equal(ownerRead.status,200);
  assert.deepEqual(await ownerRead.json(),sale);
  const otherCashierRead = await fetchCheckout(tokenFor(site,"staff-cashier-b-test"));
  assert.equal(otherCashierRead.status,404);
  assert.equal((await otherCashierRead.json()).code,"CHECKOUT_NOT_FOUND");
  assert.equal((await fetchCheckout(tokenFor(site,"staff-revoked-a"))).status,401);
  assert.equal((await fetchCheckout(tokenFor(site,"staff-owner-inactive-test"))).status,401);
  assert.equal((await fetchCheckout(tokenFor(site,"staff-cashier-b-test"),randomUUID())).status,404);
  assert.equal((await fetchCheckout(tokenFor(site,"staff-manager-a"),randomUUID())).status,404);
  const now = Math.floor(Date.now()/1000);
  const invalidTokens = [
    ["malformed", "not-a-token"],
    ["alg", tokenFor(site,"staff-cashier-a",{header:{alg:"HS512",typ:"JWT"}})],
    ["typ", tokenFor(site,"staff-cashier-a",{header:{alg:"HS256",typ:"JWS"}})],
    ["expired", tokenFor(site,"staff-cashier-a",{payload:{iat:now-100,exp:now-10}})],
    ["issuer", tokenFor(site,"staff-cashier-a",{payload:{iss:"wrong-issuer"}})],
    ["audience", tokenFor(site,"staff-cashier-a",{payload:{aud:"wrong-audience"}})],
    ["sessionVersion", tokenFor(site,"staff-cashier-a",{payload:{sv:2}})]
  ];
  for (const [label, token] of invalidTokens) {
    assert.equal((await fetchCheckout(token)).status,401,label);
  }
  assert.equal((await post({...body,payment:{method:"cash",tenderedSen:3000}})).status,409);
  assert.equal((await post(body,randomUUID())).status,409);
  let status;
  for (let attempt=0;attempt<12;attempt++) {
    await delay(250);
    status = sql(site,`SELECT status FROM outbox_events WHERE order_id='${sale.orderId}'`);
    if (status==="published") break;
  }
  assert.equal(status,"published");
  assert.equal(sql(site,`SELECT count(*) FROM payments WHERE checkout_id='${checkoutId}'`),"1");
  assert.equal(sql(site,`SELECT has_table_privilege('taukei_app','payments','INSERT,UPDATE,DELETE')`),"f");
  const counts = ["checkouts","orders","order_items","payments","payment_allocations","receipts","checkout_requests","outbox_events"]
    .map(table=>`(SELECT count(*) FROM ${table})`).join(",");
  const before = sql(site,`SELECT ${counts}`);
  const rollback = sql(site,`BEGIN; SET LOCAL ROLE taukei_app;
    SELECT api_create_sale('${randomUUID()}','${body.shiftId}','staff-cashier-a','${randomUUID()}',
      repeat('a',64),'${JSON.stringify(body.items)}','cash',2000,now())->>'totalSen'; ROLLBACK;`);
  assert.equal(rollback,"1500");
  assert.equal(sql(site,`SELECT ${counts}`),before);
  createdOrders[site].push(sale.orderId);
  results.push(sale);
  console.log(site,ready.brandName,sale.orderNumber,"RM15 recovery, conflicts, isolation, outbox, grants and rollback passed");
}
assert.notEqual(results[0].orderId,results[1].orderId);
assert.equal(results[0].orderNumber,results[1].orderNumber,"Use paired fresh volumes to compare order numbers");
const workerLogs = {
  a: run("a","logs","--no-color","--tail","1000","worker"),
  b: run("b","logs","--no-color","--tail","1000","worker")
};
for (const site of ["a","b"]) {
  const other = site==="a"?"b":"a";
  const events = workerLogs[site].split(/\r?\n/).map(line=>{
    const start = line.indexOf("{");
    if (start < 0) return undefined;
    try { return JSON.parse(line.slice(start)); } catch { return undefined; }
  }).filter(event=>event?.event==="order.updated");
  assert.ok(events.length > 0, `worker ${site} emitted order.updated`);
  assert.ok(workerLogs[site].includes(`"installationId":"${site}"`), `worker ${site} started with own installation`);
  for (const event of events) {
    assert.equal(event.installationId, site);
    const orderId = event.payload?.orderId;
    assert.equal(event.jobId, `order.updated:${orderId}:1`);
    assert.ok(createdOrders[site].includes(orderId), `worker ${site} logged only own-site order IDs`);
    assert.ok(!createdOrders[other].includes(orderId), `worker ${site} logged other site's order`);
  }
  const ownSale = results[site==="a"?0:1];
  const otherSale = results[site==="a"?1:0];
  assert.ok(events.some(event=>event.jobId===`order.updated:${ownSale.orderId}:1`), `worker ${site} logged its RM15 job`);
  assert.ok(!workerLogs[site].includes(otherSale.orderId), `worker ${site} log excludes other site's sale`);
}
