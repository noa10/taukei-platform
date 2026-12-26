import { preview } from "./server.mjs";
import { chromium } from "playwright-core";
import assert from "node:assert/strict";
import { once } from "node:events";
const live=process.env.TAUKEI_LAB_DIR;
const tls=live||process.env.TEST_GATEWAY_DIR;
const {server,admin}=live?preview(undefined,(await import("./gateway.mjs")).gateway(live,Number(process.env.API_PORT))):tls?preview(undefined,await (await import("./test-gateway.mjs")).fixture(tls)):preview();
server.listen(0, "127.0.0.1");
await once(server, "listening");
const base = "http://127.0.0.1:" + server.address().port;
const browser = await chromium.launch({ channel: "chrome" });
try {
  const staff = await browser.newPage(),
    guest = await browser.newPage({ viewport: { width: 375, height: 820 } });
  for (const p of [staff, guest]) p.setDefaultTimeout(5000);
  const click = (p, name) =>
    p.getByRole("button", { name, exact: true }).first().click();
  await staff.goto(base + "/#staff=" + admin);
  await click(staff, "Assign table");
  const link = await staff.locator("#qr a").getAttribute("href");
  await guest.goto(link);
  await guest.locator("input[type=number]").first().fill("4");
  await guest.getByLabel(/Extra Ayam/).check();
  await click(guest, "Review order");
  await guest.getByText("RM60.00").waitFor();
  await click(staff, "Menu");
  await click(staff, "Edit");
  await staff.locator("[name=price]").fill("1300");
  await click(staff, "Save to sandbox");
  await staff.getByText("Menu version 2").waitFor();
  await click(guest, "Send to kitchen");
  await guest.getByText(/Menu changed/).waitFor();
  await guest.locator("input[type=number]").first().fill("4");
  await guest.getByLabel(/Extra Ayam/).check();
  await click(guest, "Review order");
  await guest.getByText("RM64.00").waitFor();
  let lost = false;
  await guest.route("**/preview", async (route) => {
    if (!lost && route.request().postDataJSON().action === "submit") {
      lost = true;
      await route.fetch();
      await route.abort();
    } else await route.continue();
  });
  await click(guest, "Send to kitchen");
  await guest.locator("#notice:not(:empty)").waitFor();
  await guest.reload();
  await click(guest, "Retry same order");
  await guest.getByText("Unpaid · Received").waitFor();
  await click(staff, "Kitchen");
  await click(staff, "Start preparing");
  await guest.reload();
  await click(guest, "My tickets");
  await guest.getByText("Unpaid · Preparing").waitFor();
  await click(staff, "Mark ready");
  await guest.getByText("Unpaid · Ready").waitFor();
  assert.equal(await staff.locator("article").count(), 1);
  assert.equal(
    await guest.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
    true,
  );
  await click(staff, "Tables");
  const rotated = staff.waitForResponse(r => r.url().endsWith("/preview") &&
    r.request().postDataJSON()?.action === "assign");
  await click(staff, "Rotate code");
  assert.equal((await rotated).ok(),true);
  await guest.reload();
  await guest.getByText(/session ended/).waitFor();
  await click(staff, "Bills");
  let lostBill=false
  await staff.route("**/preview",async route=>{
    if(!lostBill&&route.request().postDataJSON().action==="settle"){
      lostBill=true
      await route.fetch()
      await route.abort()
    }else await route.continue()
  })
  await click(staff, "Simulate RM64.00");
  await staff.locator("#notice:not(:empty)").waitFor()
  assert.equal(lostBill,true)
  await staff.reload()
  await click(staff,"Bills")
  await staff.getByText("Recovered verified settlement").waitFor()
  assert.equal(await staff.evaluate(()=>sessionStorage.getItem("table-settlement")),null)
  await staff.getByText("Simulated RM64.00").waitFor();
  await staff.reload();
  await click(staff, "Bills");
  await staff.getByText("Simulated RM64.00").waitFor();
  if(!tls){
  await click(staff, "Drawer");
  await staff.locator("[name=count]").fill("19900");
  await staff.locator("[name=reason]").fill("Practice shortage");
  await click(staff, "Record count");
  await staff.getByText("Hold", { exact: true }).waitFor();
  await staff.locator("[name=count]").fill("20000");
  await staff.locator("[name=reason]").fill("Found missing coin");
  await click(staff, "Record recount");
  await staff.getByText("Balanced", { exact: true }).waitFor();
  await staff.locator("[name=reason]").fill("Witness requested");
  await click(staff, "Reopen review");
  await staff.getByText("Reopened", { exact: true }).waitFor();
  }
  console.log(
    "Chrome guest and staff passed: stale price, dropped reply, retry, reconnect, kitchen, rotation",
  );
} finally {
  await browser.close();
  server.close();
}
