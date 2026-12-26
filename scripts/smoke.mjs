import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHmac, randomUUID } from "node:crypto";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import { setTimeout as delay } from "node:timers/promises";
import { pathToFileURL } from "node:url";
import { parseEnv } from "node:util";
import { authChecks } from "./auth-checks.mjs";

const run = (site,...args) => execFileSync(process.execPath, ["scripts/site.mjs",site,...args], {encoding:"utf8"}).trim();
if (process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href) {
  const sql = (site,query) => run(site,"exec","-T","db","psql","-XqAt","-v","ON_ERROR_STOP=1","-U","postgres","-d","taukei","-c",query);
  const tokens={a:run("a","token"),b:run("b","token")};
  await smoke(sql,tokens,{
    readWorkerLogs:site=>run(site,"logs","--no-color","--tail","1000","worker")
  });
  await authChecks(sql,tokens);
}

async function droppedResponse(url, options) {
  let committed;
  let failure;
  const proxy = createServer(async (request,response) => {
    try {
      const chunks = [];
      for await (const chunk of request) chunks.push(chunk);
      const upstream = await fetch(url,{...options,body:Buffer.concat(chunks)});
      assert.equal(upstream.status,201);
      committed = await upstream.json();
    } catch (error) {
      failure = error;
    } finally {
      response.destroy();
    }
  });
  proxy.listen(0,"127.0.0.1");
  await once(proxy,"listening");
  try {
    await assert.rejects(fetch(`http://127.0.0.1:${proxy.address().port}`,options),TypeError);
    if (failure) throw failure;
    assert.ok(committed);
    return committed;
  } finally {
    proxy.close();
  }
}

export function missingWorkerOrders(site,workerLog,ownOrders,otherOrders) {
  const own = new Set(ownOrders);
  const fixtureIds = new Set([...ownOrders,...otherOrders]);
  const seen = new Set();
  let started = false;
  for (const line of workerLog.split(/\r?\n/)) {
    const start = line.indexOf("{");
    if (start < 0) continue;
    let event;
    try { event = JSON.parse(line.slice(start)); } catch {
      assert.ok(![...fixtureIds].some(id=>line.includes(id)), `worker ${site} logged a malformed fixture event`);
      continue;
    }
    if (event?.event==="worker_started") {
      assert.equal(event.installationId,site);
      started = true;
    }
    if (event?.event==="order.updated") assert.equal(event.installationId,site);
    const payloadId = event?.payload?.orderId;
    const jobReferencesFixture = typeof event?.jobId==="string" && [...fixtureIds].some(id=>event.jobId.includes(id));
    if (!fixtureIds.has(payloadId) && !jobReferencesFixture) continue;
    assert.equal(event.event,"order.updated");
    assert.ok(own.has(payloadId), `worker ${site} logged a foreign or missing fixture payload ID`);
    assert.equal(event.jobId,`order.updated:${payloadId}:1`);
    seen.add(payloadId);
  }
  assert.ok(!otherOrders.some(id=>workerLog.includes(id)), `worker ${site} log contains an opposite-site order ID`);
  return {started, missing:ownOrders.filter(id=>!seen.has(id))};
}

export async function smoke(sql,tokens,{jwtKeys,readWorkerLogs,sessionVersion=2}={}) {
const keyFor = (site) => jwtKeys?.[site] ?? parseEnv(readFileSync(`.runtime/${site}.env`, "utf8")).JWT_KEY;
const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const tokenFor = (site, sub, {header, payload} = {}) => {
  const now = Math.floor(Date.now()/1000);
  const data = encode(header ?? {alg:"HS256",typ:"JWT"})+"."+encode({
    sub, iss:"taukei-local-auth", aud:"taukei-api", sv:sub.endsWith("-test")?1:sessionVersion, iat:now, exp:now+3600, inst:site, ...payload
  });
  return data+"."+createHmac("sha256", keyFor(site)).update(data).digest("base64url");
};
const checkoutId = randomUUID();
const key = randomUUID();
const body = {
  checkoutId, shiftId:"shift-synthetic-001",
  items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
  payment:{method:"cash",tenderedSen:2000}
};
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
  sql(site,`INSERT INTO outlet_memberships (staff_id, outlet_id, role, active) VALUES
    ('staff-owner-test','outlet-synthetic','owner',true),
    ('staff-owner-inactive-test','outlet-synthetic','owner',true),
    ('staff-cashier-b-test','outlet-synthetic','cashier',true)
    ON CONFLICT (staff_id, outlet_id) DO UPDATE SET role=EXCLUDED.role, active=EXCLUDED.active`);
  const headers = {authorization:`Bearer ${tokens[site]}`};
  const identity = await fetch(`${url}/auth/identity`, {headers});
  assert.equal(identity.status, 200);
  assert.equal(identity.headers.get("cache-control"), "no-store");
  assert.deepEqual(await identity.json(), {
    staffId: "staff-cashier-a", role: "cashier", merchantId: "merchant-synthetic",
    outletId: "outlet-synthetic", installationId: site
  });
  const foreignIdentity = await fetch(`${url}/auth/identity`, {
    headers: {authorization: `Bearer ${tokens[site === "a" ? "b" : "a"]}`}
  });
  assert.equal(foreignIdentity.status, 401);
  const lookup = () => fetch(`${url}/checkouts/${checkoutId}`,{headers});
  const fetchCheckout = (auth, id=checkoutId) => fetch(`${url}/checkouts/${id}`,{
    headers:{authorization:`Bearer ${auth}`}
  });
  const options = (payload=body,id=key,auth=headers) => ({
    method:"POST",headers:{...auth,"Content-Type":"application/json","Idempotency-Key":id},
    body:JSON.stringify(payload)
  });
  const post = (payload=body,id=key,auth=headers) => fetch(`${url}/sales`,options(payload,id,auth));
  assert.equal((await post(body,key,{authorization:`Bearer ${tokens[site==="a"?"b":"a"]}`})).status,401);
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
    const payload = {...body,checkoutId:randomUUID(),items:[{...body.items[0],modifierIds}]};
    const plainKey = randomUUID();
    const [plain,retry] = await Promise.all([post(payload,plainKey),post(payload,plainKey)]);
    assert.equal(plain.status,201);
    assert.equal(retry.status,201);
    const original = await plain.json();
    assert.equal(original.totalSen,1200);
    assert.deepEqual(await retry.json(),original);
    createdOrders[site].push(original.orderId);
  }
  const lost = await droppedResponse(`${url}/sales`,options());
  assert.deepEqual(await (await lookup()).json(),lost);
  const replies = await Promise.all([post(),post()]);
  const sale = await replies[0].json();
  assert.deepEqual(sale,lost);
  assert.deepEqual(replies.map(reply=>reply.status),[201,201],JSON.stringify(sale));
  assert.deepEqual(await replies[1].json(),sale);
  assert.equal(sale.totalSen,1500);
  assert.equal(sale.changeSen,500);
  assert.equal((await lookup()).status,200);
  assert.deepEqual(await (await lookup()).json(),sale);
  const shift = (id, auth=headers) => fetch(`${url}/cash/shift/${id}`,{headers:auth});
  const manager = tokenFor(site,"staff-manager-a");
  assert.equal((await shift(body.shiftId)).status,200);
  assert.equal((await shift("missing")).status,403);
  assert.equal((await shift(body.shiftId,{authorization:`Bearer ${manager}`})).status,403);
  const confirm = (token=manager,receiptId=sale.receiptId,reason="Drawer verified") =>
    fetch(`${url}/cash/confirm`,{method:"POST",headers:{
      authorization:`Bearer ${token}`,"content-type":"application/json"
    },body:JSON.stringify({checkoutId,receiptId,reason})});
  assert.equal((await confirm(tokens[site])).status,403);
  assert.equal((await confirm(manager,randomUUID())).status,409);
  assert.deepEqual((await Promise.all([confirm(),confirm()])).map(r=>r.status),[201,201]);
  assert.equal((await confirm(manager,sale.receiptId,"Changed reason")).status,409);
  assert.equal(sql(site,`SELECT count(*) FROM cash_resolutions WHERE checkout_id='${checkoutId}' AND manager_id='staff-manager-a'`),"1");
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
    ["sessionVersion", tokenFor(site,"staff-cashier-a",{payload:{sv:sessionVersion+1}})]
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
  assert.equal(sql(site,`SELECT count(*) FROM receipts WHERE order_id='${sale.orderId}'`),"1");
  assert.equal(sql(site,`SELECT count(*) FROM orders o JOIN payments p USING (checkout_id,sale_id)
    JOIN receipts r ON r.payment_id=p.id AND r.order_id=o.id
    WHERE o.checkout_id='${checkoutId}' AND r.id='${sale.receiptId}'
    AND o.total_sen=1500 AND p.total_sen=1500 AND r.total_sen=1500`),"1");
  assert.equal(sql(site,`SELECT count(*) FROM payments WHERE checkout_id='${checkoutId}'`),"1");
  assert.equal(sql(site,`SELECT has_table_privilege('taukei_app','payments','INSERT,UPDATE,DELETE')`),"f");
  assert.equal(sql(site,`SELECT has_table_privilege('taukei_app','staff','SELECT')`),"f");
  assert.equal(sql(site,`SELECT has_table_privilege('taukei_app','web_sessions','SELECT')`),"f");
  const counts = ["checkouts","orders","order_items","payments","payment_allocations","receipts","checkout_requests","outbox_events"]
    .map(table=>`(SELECT count(*) FROM ${table})`).join(",");
  const before = sql(site,`SELECT ${counts}`);
  const apiHost = `127.0.0.1:${site==="a"?3101:3102}`;
  const rollback = sql(site,`BEGIN; SET LOCAL ROLE taukei_app;
    SELECT api_create_sale_scoped(
      '${site}','${apiHost}','staff-cashier-a',${sessionVersion},NULL,'${randomUUID()}','${body.shiftId}','${randomUUID()}',
      repeat('a',64),'${JSON.stringify(body.items)}','cash',2000,now()
    )->>'totalSen'; ROLLBACK;`);
  assert.equal(rollback,"1500");
  assert.equal(sql(site,`SELECT ${counts}`),before);
  assert.equal(sql(site,`SELECT has_table_privilege('taukei_app','retired_idempotency_keys','SELECT,INSERT,UPDATE,DELETE')`),"f");
  assert.equal(sql(site,`SELECT has_function_privilege('taukei_app','api_retire_idempotency_key(text)','EXECUTE')`),"f");
  sql(site,`SELECT api_retire_idempotency_key('${key}')`);
  sql(site,`SELECT api_retire_idempotency_key('${key}')`);
  const retiredSettled = await post();
  assert.equal(retiredSettled.status,409);
  assert.equal((await retiredSettled.json()).code,"IDEMPOTENCY_KEY_RETIRED");
  const retiredChangedPayload = await post({...body,payment:{method:"cash",tenderedSen:3000}});
  assert.equal(retiredChangedPayload.status,409);
  assert.equal((await retiredChangedPayload.json()).code,"IDEMPOTENCY_KEY_RETIRED");
  assert.equal((await lookup()).status,200);
  assert.deepEqual(await (await lookup()).json(),sale);
  assert.equal(sql(site,`SELECT count(*) FROM payments WHERE checkout_id='${checkoutId}'`),"1");
  const unusedKey = randomUUID();
  const unusedCheckoutId = randomUUID();
  const beforeUnusedRetirement = sql(site,`SELECT ${counts}`);
  sql(site,`SELECT api_retire_idempotency_key('${unusedKey}')`);
  sql(site,`SELECT api_retire_idempotency_key('${unusedKey}')`);
  assert.equal(sql(site,`SELECT ${counts}`),beforeUnusedRetirement);
  const retiredUnused = await post({...body,checkoutId:unusedCheckoutId},unusedKey);
  assert.equal(retiredUnused.status,409);
  assert.equal((await retiredUnused.json()).code,"IDEMPOTENCY_KEY_RETIRED");
  assert.equal(sql(site,`SELECT ${counts}`),beforeUnusedRetirement);
  assert.equal(sql(site,`SELECT count(*) FROM checkouts WHERE id='${unusedCheckoutId}'`),"0");
  assert.equal((await fetchCheckout(tokenFor(site,"staff-cashier-a"),unusedCheckoutId)).status,404);
  createdOrders[site].push(sale.orderId);
  results.push(sale);
  console.log(site,ready.brandName,sale.orderNumber,"RM15 recovery, conflicts, retirement, isolation, outbox, grants and rollback passed");
}
assert.notEqual(results[0].orderId,results[1].orderId);
assert.equal(results[0].orderNumber,results[1].orderNumber,"Use paired fresh volumes to compare order numbers");
for (const site of ["a","b"]) {
  const other = site==="a"?"b":"a";
  const ownIds = createdOrders[site].map(id=>`'${id}'`).join(",");
  const otherIds = createdOrders[other].map(id=>`'${id}'`).join(",");
  assert.equal(sql(site,`SELECT count(*) FROM outbox_events WHERE order_id IN (${otherIds})`),"0");
  if (!readWorkerLogs) continue;
  let evidence;
  let published;
  for (let attempt=0;attempt<12;attempt++) {
    published = sql(site,`SELECT count(*) FROM outbox_events WHERE order_id IN (${ownIds}) AND status='published'`);
    evidence = missingWorkerOrders(site,readWorkerLogs(site),createdOrders[site],createdOrders[other]);
    if (evidence.started && evidence.missing.length===0 && published===String(createdOrders[site].length)) break;
    await delay(250);
  }
  assert.ok(evidence.started, `worker ${site} started with its own installation`);
  assert.equal(evidence.missing.length,0, `worker ${site} did not log every current order`);
  assert.equal(published,String(createdOrders[site].length), `worker ${site} did not publish every current order`);
}
return results;
}
