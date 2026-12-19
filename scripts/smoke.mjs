import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { setTimeout as delay } from "node:timers/promises";

const run = (site,...args) => execFileSync(process.execPath, ["scripts/site.mjs",site,...args], {encoding:"utf8"}).trim();
const sql = (site,query) => run(site,"exec","-T","db","psql","-XqAt","-v","ON_ERROR_STOP=1","-U","postgres","-d","taukei","-c",query);
const checkoutId = randomUUID();
const key = randomUUID();
const body = {
  checkoutId, shiftId:"shift-synthetic-001",
  items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
  payment:{method:"cash",tenderedSen:2000}
};
const tokens = {a:run("a","token"),b:run("b","token")};
const results = [];
for (const site of ["a","b"]) {
  const url = `http://127.0.0.1:${site==="a"?3101:3102}/api/v1`;
  const ready = await (await fetch(`${url}/health/ready`)).json();
  assert.equal(ready.installationId,site);
  const headers = {authorization:`Bearer ${tokens[site]}`};
  const lookup = () => fetch(`${url}/checkouts/${checkoutId}`,{headers});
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
    assert.equal((await plain.json()).totalSen,1200);
  }
  const replies = await Promise.all([post(),post()]);
  const sale = await replies[0].json();
  assert.deepEqual(replies.map(reply=>reply.status),[201,201],JSON.stringify(sale));
  assert.deepEqual(await replies[1].json(),sale);
  assert.equal(sale.totalSen,1500);
  assert.equal(sale.changeSen,500);
  assert.deepEqual(await (await lookup()).json(),sale);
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
  results.push(sale);
  console.log(site,ready.brandName,sale.orderNumber,"RM15 recovery, conflicts, isolation, outbox, grants and rollback passed");
}
assert.notEqual(results[0].orderId,results[1].orderId);
assert.equal(results[0].orderNumber,results[1].orderNumber,"Use paired fresh volumes to compare order numbers");
