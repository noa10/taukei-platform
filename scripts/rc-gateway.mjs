// Private synthetic sites only. Forward the same loopback port over SSH.
import { createServer, request } from 'node:http';
import { lstat, readFile, realpath } from 'node:fs/promises';
import { extname } from 'node:path';
import { pipeline } from 'node:stream';

const site = process.argv[2];
if (process.argv.length !== 3 || !['a', 'b'].includes(site)) {
  console.error('Usage: node scripts/rc-gateway.mjs a|b');
  process.exit(1);
}
const host = '127.0.0.1';
const [port, api] = site === 'a' ? [45173, 43101] : [45174, 43102];
const authority = `${host}:${port}`;
const origin = `http://${authority}`;
const cookiePrefix = `taukei_session_${site}=`;
let dist;
const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css',
  '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.txt': 'text/plain' };

async function buildFile(path) {
  const file = dist + path;
  if (await realpath(file) !== file || !(await lstat(file)).isFile()) throw Error();
  return readFile(file);
}
try {
  dist = await realpath('apps/web/dist');
  await buildFile('/index.html');
} catch {
  console.error('Missing or unsafe apps/web/dist/index.html');
  process.exit(1);
}

function allowed(req, read) {
  const h = req.headers;
  if (req.headersDistinct.host?.length !== 1 || h.host !== authority) return false;
  if ((!read || h.origin !== undefined) && h.origin !== origin) return false;
  if (h.referer !== undefined && (req.headersDistinct.referer.length !== 1 || !h.referer.startsWith(origin + '/'))) return false;
  const siteHeader = h['sec-fetch-site'];
  return siteHeader === undefined || siteHeader === 'same-origin' || (read && siteHeader === 'none');
}

function proxy(req, res) {
  const headers = { host: `${host}:${api}` };
  for (const key of ['accept', 'authorization', 'content-type', 'content-length', 'idempotency-key', 'x-csrf-token', 'last-event-id']) {
    if (req.headers[key] !== undefined) headers[key] = req.headers[key];
  }
  // Browser cookies are shared across ports on 127.0.0.1.
  const cookies = req.headers.cookie?.split(';').map(c => c.trim()).filter(c => c.startsWith(cookiePrefix));
  if (cookies?.length) headers.cookie = cookies.join('; ');
  const upstream = request({ host, port: api, method: req.method, path: req.url, headers, agent: false }, reply => {
    for (const key of ['content-type', 'content-disposition', 'retry-after']) {
      if (reply.headers[key]) res.setHeader(key, reply.headers[key]);
    }
    const sessions = reply.headers['set-cookie']?.filter(c => c.startsWith(cookiePrefix));
    if (sessions?.length) res.setHeader('Set-Cookie', sessions);
    res.writeHead(reply.statusCode);
    res.flushHeaders();
    pipeline(reply, res, () => {});
  });
  upstream.on('error', () => {
    if (res.headersSent) res.destroy();
    else if (!res.destroyed) res.writeHead(502).end();
  });
  upstream.setTimeout(60000, () => upstream.destroy());
  res.on('close', () => upstream.destroy());
  req.on('error', () => upstream.destroy());
  req.pipe(upstream);
}

const server = createServer(async (req, res) => {
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Content-Security-Policy', "default-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'; img-src 'self' data:");
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
  res.setHeader('Referrer-Policy', 'same-origin');
  const read = ['GET', 'HEAD'].includes(req.method);
  if (!allowed(req, read)) return res.writeHead(403).end();
  const [path] = req.url.split('?', 1);
  if (/^\/api\/v1\/[a-zA-Z0-9_-]+(?:\/[a-zA-Z0-9_-]+)*(?:\.csv)?$/.test(path)) {
    if (!read && !['POST', 'DELETE'].includes(req.method)) return res.writeHead(405).end();
    return proxy(req, res);
  }
  if (!read) return res.writeHead(405).end();
  const file = path === '/' ? '/index.html' : path;
  if (!/^\/(?:index|manager|kitchen|station|prices|shift)\.html$/.test(file)
    && !/^\/assets\/[\w-]+\.(?:css|js|woff2|svg)$/.test(file)
    && !/^\/(?:kitchen\/)?tauke-receipt-(?:icon|logo)\.svg$/.test(file)
    && !/^\/kitchen\/(?:dm-sans|fraunces)\.woff2$/.test(file)
    && !/^\/(?:kitchen|licenses)\/(?:DM-Sans|Fraunces)\.txt$/.test(file)) return res.writeHead(404).end();
  try {
    const data = await buildFile(file);
    res.writeHead(200, { 'Content-Type': types[extname(file)], 'Content-Length': data.length }).end(data);
  } catch {
    res.writeHead(404).end();
  }
});
server.maxHeadersCount = 0; // Avoid truncating duplicate origin/host checks. Node still limits total header bytes.
server.listen(port, host, () => console.log(`RC ${site} listening on ${origin}`));
