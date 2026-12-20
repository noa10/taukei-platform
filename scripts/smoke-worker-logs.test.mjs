import assert from "node:assert/strict";
import test from "node:test";
import { missingWorkerOrders } from "./smoke.mjs";

const own = ["a-first","a-second","a-rm15"];
const other = ["b-first","b-second","b-rm15"];
const started = {event:"worker_started",installationId:"a"};
const event = (id,fields={}) => ({
  event:"order.updated",installationId:"a",jobId:`order.updated:${id}:1`,payload:{orderId:id},...fields
});
const scan = (...events) => missingWorkerOrders("a",events.map(e=>typeof e==="string"?e:`worker-1  | ${JSON.stringify(e)}`).join("\n"),own,other);
const local = own.map(id=>event(id));

test("accepts all current local jobs, duplicate attempts, and unrelated previous jobs",()=>{
  assert.deepEqual(scan(started,...local,local[0],event("unrelated")),{started:true,missing:[]});
});
test("requires every current job and its structured worker start",()=>{
  assert.deepEqual(scan(local[2]),{started:false,missing:[own[0],own[1]]});
});
test("rejects opposite-site job IDs, even if the payload suggests it is unrelated",()=>{
  assert.throws(()=>scan(started,...local,event(other[0],{payload:{orderId:"unrelated"}})),/foreign or missing/);
  assert.throws(()=>scan(started,...local,event("unrelated",{jobId:`bad-format:${other[0]}`})),/foreign or missing/);
});
test("rejects an opposite-site payload with an unrelated job ID",()=>{
  assert.throws(()=>scan(started,...local,event("unrelated",{payload:{orderId:other[1]}})),/foreign or missing/);
});
test("rejects missing or mismatched fixture payload and job IDs",()=>{
  assert.throws(()=>scan(started,...local,event(own[2],{payload:undefined})),/foreign or missing/);
  assert.throws(()=>scan(started,...local,event(own[2],{payload:{orderId:own[0]}})),/order\.updated:a-first:1/);
  assert.throws(()=>scan(started,...local,event(own[2],{jobId:`order.updated:${own[2]}:2`})),/order\.updated:a-rm15:1/);
});
test("rejects malformed fixture records without matching an unrelated log tail",()=>{
  assert.throws(()=>scan(started,...local,`worker-1  | {"jobId":"order.updated:${own[2]}:1"`),/malformed fixture/);
  assert.deepEqual(scan(started,...local,"worker-1  | {unrelated noise"),{started:true,missing:[]});
});
test("retains the opposite-site exclusion across raw log output",()=>{
  assert.throws(()=>scan(started,...local,`worker-1  | unexpected reference ${other[2]}`),/opposite-site order ID/);
});
test("retains the installation check even for unrelated structured orders",()=>{
  assert.throws(()=>scan(started,...local,event("unrelated",{installationId:"b"})),/Expected values/);
});
