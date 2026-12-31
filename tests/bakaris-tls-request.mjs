// HTTPS client for the disposable mTLS rehearsal. Secrets stay in the private scratch directory.
import { readFileSync, writeFileSync } from 'node:fs';
import https from 'node:https';

const [scratch, port, certName, host, path, authName, ...args] = process.argv.slice(2);
let method = 'GET';
let headersPath;
let body;
const headers = { host };
function addHeader(line) {
  const colon = line.indexOf(':');
  if (colon <= 0) throw new Error('Invalid header');
  headers[line.slice(0, colon).trim()] = line.slice(colon + 1).trim();
}
if (authName !== '-') {
  const authorization = readFileSync(`${scratch}/${authName}`, 'utf8').trim();
  if (authorization) addHeader(authorization);
}
for (let i = 0; i < args.length; i += 2) {
  if (args[i] === '-X') method = args[i + 1];
  else if (args[i] === '-H') addHeader(args[i + 1]);
  else if (args[i] === '-D') headersPath = args[i + 1];
  else if (args[i] === '--json') {
    body = readFileSync(args[i + 1]);
    headers['Content-Type'] = 'application/json';
    headers['Content-Length'] = body.length;
  } else throw new Error(`Unsupported request option: ${args[i]}`);
}
const options = {
  hostname: '127.0.0.1', servername: 'pos.bakaris-synthetic.test',
  port: Number(port), path: `/api/v1${path}`, method,
  ca: readFileSync(`${scratch}/ca.crt`), headers,
  rejectUnauthorized: true, minVersion: 'TLSv1.3',
};
if (certName !== '-') {
  options.cert = readFileSync(`${scratch}/${certName}.crt`);
  options.key = readFileSync(`${scratch}/${certName}.key`);
}
const request = https.request(options, response => {
  const chunks = [];
  response.on('data', chunk => chunks.push(chunk));
  response.on('end', () => {
    writeFileSync(`${scratch}/response`, Buffer.concat(chunks));
    if (headersPath) {
      const raw = [];
      for (let i = 0; i < response.rawHeaders.length; i += 2)
        raw.push(`${response.rawHeaders[i]}: ${response.rawHeaders[i + 1]}`);
      writeFileSync(headersPath, `${raw.join('\r\n')}\r\n`);
    }
    process.stdout.write(String(response.statusCode));
  });
});
request.setTimeout(5000, () => request.destroy(new Error('request timed out')));
request.on('error', error => {
  // A missing client certificate must specifically fail at the TLS handshake.
  if (certName === '-' && ['ERR_SSL_TLSV13_ALERT_CERTIFICATE_REQUIRED', 'ERR_SSL_SSLV3_ALERT_HANDSHAKE_FAILURE'].includes(error.code)) {
    process.stdout.write('rejected');
  } else {
    console.error(`TLS request failed (${error.code || error.message})`);
    process.exitCode = 1;
  }
});
request.end(body);
