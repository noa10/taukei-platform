import { readFileSync } from "node:fs";
import type { IncomingMessage, ServerResponse } from "node:http";
import { TLSSocket } from "node:tls";

export function deviceGate(env: NodeJS.ProcessEnv) {
  const prefix = "TAUKEI_MTLS_";
  if (!Object.keys(env).some(name => name.startsWith(prefix))) return;
  function required(name: string) {
    const value = env[prefix + name]?.trim();
    if (!value) throw Error("Missing " + prefix + name);
    return value;
  }
  const pins = required("PINS").split(",").map(v => v.trim().toUpperCase());
  if (!pins.every(pin => /^(?:[A-F0-9]{2}:){31}[A-F0-9]{2}$/.test(pin)))
    throw Error("Expected colon-delimited SHA256 device fingerprints");
  return {
    httpsOptions: {
      key: readFileSync(required("KEY")),
      cert: readFileSync(required("CERT")),
      ca: readFileSync(required("CA")),
      minVersion: "TLSv1.3" as const,
      requestCert: true,
      rejectUnauthorized: true,
    },
    verify(req: IncomingMessage, res: ServerResponse, next: () => void) {
      const socket = req.socket;
      if (socket instanceof TLSSocket && socket.authorized) {
        const peer = socket.getPeerCertificate();
        if (peer && pins.includes(peer.fingerprint256) && Date.parse(peer.valid_to) > Date.now())
          return next();
      }
      res.writeHead(403, {Connection: "close", "Cache-Control": "no-store"});
      res.end();
    },
  };
}
