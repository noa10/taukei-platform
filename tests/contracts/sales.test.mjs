import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { Configuration, ResponseError, SalesApi } from '../../packages/api-client-ts/dist/index.js';

function client(site, identity) {
  const accessToken = identity && execFileSync(process.execPath, ['scripts/site.mjs', identity, 'token'], {
    encoding: 'utf8',
  }).trim();
  return new SalesApi(new Configuration({
    basePath: `http://127.0.0.1:${site === 'a' ? 3101 : 3102}`,
    accessToken,
  }));
}

function expectStatus(request, status) {
  return assert.rejects(request, asyncError =>
    asyncError instanceof ResponseError && asyncError.response.status === status);
}

test('recover one RM15 receipt per installation after retry', async () => {
  const checkoutId = randomUUID();
  const createSaleDto = {
    checkoutId,
    shiftId: 'shift-synthetic-001',
    items: [{ productId: 'nasi-lemak-ayam', quantity: 1, modifierIds: ['extra-ayam'] }],
    payment: { method: 'cash', tenderedSen: 2000 },
  };
  const attempt = { idempotencyKey: randomUUID(), createSaleDto };
  const receipts = new Set();
  for (const site of ['a', 'b']) {
    const api = client(site, site);
    for (const identity of [undefined, site === 'a' ? 'b' : 'a']) {
      const unauthorized = client(site, identity);
      await expectStatus(unauthorized.salesControllerCreateSale(attempt), 401);
      await expectStatus(unauthorized.salesControllerGetCheckout({ checkoutId }), 401);
    }
    await expectStatus(api.salesControllerGetCheckout({ checkoutId }), 404);
    const [original, retry] = await Promise.all([
      api.salesControllerCreateSaleRaw(attempt),
      api.salesControllerCreateSale(attempt),
    ]);
    assert.equal(original.raw.status, 201);
    const sale = await original.value();
    assert.deepEqual(retry, sale);
    assert.equal(sale.totalSen, 1500);
    assert.equal(sale.tenderedSen, 2000);
    assert.equal(sale.changeSen, 500);
    assert.ok(sale.receiptId && sale.saleId && sale.orderId);
    receipts.add(sale.receiptId);
    await expectStatus(api.salesControllerCreateSale({
      ...attempt,
      createSaleDto: { ...createSaleDto, payment: { method: 'cash', tenderedSen: 3000 } },
    }), 409);
    await expectStatus(api.salesControllerCreateSale({ ...attempt, idempotencyKey: randomUUID() }), 409);
    assert.deepEqual(await client(site, site).salesControllerGetCheckout({ checkoutId }), sale);
  }
  assert.equal(receipts.size, 2);
});
