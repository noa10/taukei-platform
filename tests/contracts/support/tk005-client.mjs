import assert from 'node:assert/strict';
import { closeSync, fsyncSync, openSync, readFileSync, writeFileSync } from 'node:fs';

// A synthetic API client, not the browser till. Tokens are never persisted with the intent.
const [mode, path, base] = process.argv.slice(2);
const bearer = process.env.TAUKEI_TK005_CLIENT_TOKEN;
assert.ok(bearer && path && ['record-drop', 'replay'].includes(mode));
assert.match(base, /^http:\/\/127\.0\.0\.1:[0-9]{1,5}\/api\/v1$/);
if (mode === 'record-drop') {
  const chunks = [];
  let length = 0;
  for await (const chunk of process.stdin) {
    length += chunk.length;
    assert.ok(length < 16384, 'synthetic attempt too large');
    chunks.push(chunk);
  }
  const input = JSON.parse(Buffer.concat(chunks).toString());
  assert.deepEqual(Object.keys(input).sort(), ['body', 'key']);
  const fd = openSync(path, 'wx', 0o600);
  try { writeFileSync(fd, `${JSON.stringify(input)}\n`); fsyncSync(fd); }
  finally { closeSync(fd); }
}
const input = JSON.parse(readFileSync(path, 'utf8'));
const result = await fetch(`${base}/sales`, {
  method: 'POST', headers: { authorization: `Bearer ${bearer}`, connection: 'close', 'content-type': 'application/json', 'idempotency-key': input.key },
  body: JSON.stringify(input.body), redirect: 'error', signal: AbortSignal.timeout(25000),
}).then(async response => ({ status: response.status, body: await response.json() }), error => {
  if (mode !== 'record-drop' || !(error instanceof TypeError)) throw error;
  return { lost: true };
});
if (mode === 'record-drop') assert.deepEqual(result, { lost: true });
console.log(JSON.stringify(result));
