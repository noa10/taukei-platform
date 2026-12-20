import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { ApiErrorDtoFromJSON, Configuration, ResponseError, SalesApi } from '../../packages/api-client-ts/dist/index.js';

function client(site, identity) {
  const port = Number(process.env[`TAUKEI_PORT_${site.toUpperCase()}`] ?? (site === 'a' ? 3101 : 3102));
  assert.ok(Number.isInteger(port) && port > 0 && port <= 65535);
  const accessToken = identity && execFileSync(process.execPath, ['scripts/site.mjs', identity, 'token'], {
    encoding: 'utf8',
  }).trim();
  return new SalesApi(new Configuration({
    basePath: `http://127.0.0.1:${port}`,
    accessToken,
  }));
}

async function expectStatus(request, status, code) {
  try {
    await request;
  } catch (error) {
    assert.ok(error instanceof ResponseError);
    assert.equal(error.response.status, status);
    const problem = ApiErrorDtoFromJSON(await error.response.json());
    assert.equal(problem.statusCode, status);
    assert.ok(problem.code && problem.message);
    if (code) assert.equal(problem.code, code);
    return;
  }
  assert.fail(`Expected HTTP ${status}`);
}

function retireKey(site, idempotencyKey) {
  execFileSync(process.execPath, [
    'scripts/site.mjs', site, 'exec', '-T', 'db', 'psql', '-XqAt',
    '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'taukei',
    '-c', `SELECT api_retire_idempotency_key('${idempotencyKey}')`,
  ], { encoding: 'utf8' });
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
    }), 409, 'IDEMPOTENCY_CONFLICT');
    await expectStatus(api.salesControllerCreateSale({ ...attempt, idempotencyKey: randomUUID() }), 409, 'CHECKOUT_ALREADY_PAID');
    assert.deepEqual(await client(site, site).salesControllerGetCheckout({ checkoutId }), sale);
    retireKey(site, attempt.idempotencyKey);
    retireKey(site, attempt.idempotencyKey);
    await expectStatus(api.salesControllerCreateSale(attempt), 409, 'IDEMPOTENCY_KEY_RETIRED');
    await expectStatus(api.salesControllerCreateSale({
      ...attempt,
      createSaleDto: { ...createSaleDto, payment: { method: 'cash', tenderedSen: 3000 } },
    }), 409, 'IDEMPOTENCY_KEY_RETIRED');
    assert.deepEqual(await client(site, site).salesControllerGetCheckout({ checkoutId }), sale);
    const unused = { idempotencyKey: randomUUID(), createSaleDto: { ...createSaleDto, checkoutId: randomUUID() } };
    retireKey(site, unused.idempotencyKey);
    retireKey(site, unused.idempotencyKey);
    await expectStatus(api.salesControllerCreateSale(unused), 409, 'IDEMPOTENCY_KEY_RETIRED');
    await expectStatus(api.salesControllerGetCheckout({ checkoutId: unused.createSaleDto.checkoutId }), 404);
  }
  assert.equal(receipts.size, 2);
});
