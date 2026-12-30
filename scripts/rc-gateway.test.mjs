import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdir, mkdtemp, rm, symlink, writeFile } from 'node:fs/promises';
import { createServer, request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

const script = join(import.meta.dirname, 'rc-gateway.mjs');
const host = '127.0.0.1';
for (const [site, port, api] of [['a', 45173, 43101], ['b', 45174, 43102]]) {
  test(`site ${site} serves only build files and proxies to its own API`, { timeout: 10000 }, async t => {
    const cwd = await mkdtemp(join(tmpdir(), 'rc-test-'));
    t.after(() => rm(cwd, { recursive: true, force: true }));
    const dist = join(cwd, 'build');
    await mkdir(join(cwd, 'apps/web'), { recursive: true });
    await symlink(dist, join(cwd, 'apps/web/dist'));
    await mkdir(join(dist, 'assets'), { recursive: true });
    for (const file of ['index.html', 'shift.html', 'assets/main.js', '.env', 'assets/main.js.map']) {
      await writeFile(join(dist, file), file);
    }
    await symlink(join(dist, '.env'), join(dist, 'assets/link.js'));
    const seen = [];
    const upstream = createServer(async (req, res) => {
      let body = '';
      for await (const chunk of req) body += chunk;
      seen.push({ headers: req.headers, path: req.url, body });
      res.writeHead(201, { 'Set-Cookie': `taukei_session_${site}=demo; HttpOnly`, 'Access-Control-Allow-Origin': '*' });
      res.end('ok');
    });
    await once(upstream.listen(api, host), 'listening');
    t.after(() => upstream.close());
    const child = spawn(process.execPath, [script, site], { cwd });
    const exit = once(child, 'exit');
    let logs = '';
    for (const stream of [child.stdout, child.stderr]) stream.on('data', data => logs += data);
    t.after(async () => { child.kill(); await exit; assert.doesNotMatch(logs, /private-token/); });
    assert.equal(await Promise.race([once(child.stdout, 'data').then(() => true), exit.then(() => false)]), true, logs);
    function send(path, headers = {}, method = 'GET') {
      return new Promise((resolve, reject) => {
        request({ host, port, path, headers, method }, async res => {
          let body = '';
          for await (const part of res) body += part;
          resolve({ status: res.statusCode, headers: res.headers, body });
        }).on('error', reject).end(method === 'POST' ? '{}' : undefined);
      });
    }
    const home = await send('/');
    assert.equal(home.body, 'index.html');
    assert.match(home.headers['content-security-policy'], /frame-ancestors 'none'/);
    assert.equal((await send('/assets/main.js?v=1')).body, 'assets/main.js');
    for (const path of ['/.env', '/assets/link.js', '/assets/main.js.map', '/assets/../index.html', '//index.html', '/api/v1/%2e%2e/admin']) {
      assert.ok((await send(path)).status >= 400, path);
    }
    const path = '/api/v1/auth/session?test=1';
    for (const headers of [{ host: 'localhost:' + port }, { origin: 'null' }, { 'sec-fetch-site': 'same-site' }, { referer: 'https://example.com/' }]) {
      assert.equal((await send(path, headers)).status, 403);
    }
    assert.equal((await send(path, {}, 'POST')).status, 403);
    assert.equal(seen.length, 0);
    const result = await send(path, { origin: `http://${host}:${port}`, authorization: 'Bearer private-token',
      cookie: 'taukei_session_a=one; taukei_session_b=two', 'x-forwarded-host': 'foreign', 'idempotency-key': 'key' }, 'POST');
    assert.equal(result.status, 201);
    assert.equal(result.body, 'ok');
    assert.equal(result.headers['access-control-allow-origin'], undefined);
    assert.deepEqual(result.headers['set-cookie'], [`taukei_session_${site}=demo; HttpOnly`]);
    const [call] = seen;
    assert.equal(call.headers.host, `${host}:${api}`);
    assert.equal(call.headers.authorization, 'Bearer private-token');
    assert.equal(call.headers.cookie, site === 'a' ? 'taukei_session_a=one' : 'taukei_session_b=two');
    assert.equal(call.headers['x-forwarded-host'], undefined);
    assert.equal(call.headers['idempotency-key'], 'key');
    assert.equal(call.body, '{}');
    assert.equal(call.path, path);
    assert.equal((await send('/shift.html')).body, 'shift.html');
  });
}
