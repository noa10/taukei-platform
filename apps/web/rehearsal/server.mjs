import {gateway} from "./gateway.mjs";
import { createServer } from "node:http";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
import QRCode from "qrcode";
import { shop } from "./service.mjs";

export function preview(path, store=shop(path)) {
  const admin = randomUUID();
  const files = new Map([
    ["/", ["index.html", "text/html"]],
    ["/ui.js", ["ui.js", "text/javascript"]],
    ["/style.css", ["style.css", "text/css"]],
    ["/dm", ["../src/fonts/dm-sans.woff2", "font/woff2"]],
    ["/fraunces", ["../src/fonts/fraunces.woff2", "font/woff2"]],
  ]);
  const server = createServer(async (req, res) => {
    const host = "127.0.0.1:" + server.address().port;
    const origin = "http://" + host;
    res.setHeader("Cache-Control", "no-store");
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader(
      "Content-Security-Policy",
      "default-src 'self'; img-src data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    );
    const send = (code, data) => {
      res.writeHead(code, { "Content-Type": "application/json" });
      res.end(JSON.stringify(data));
    };
    try {
      if (req.headers.host !== host)
        return send(403, { error: "Loopback only" });
      if (req.method === "GET" && files.has(req.url)) {
        const [file, type] = files.get(req.url);
        const body = readFileSync(new URL(file, import.meta.url));
        res.writeHead(200, { "Content-Type": type });
        return res.end(body);
      }
      if (
        req.method !== "POST" ||
        req.url !== "/preview" ||
        req.headers.origin !== origin ||
        req.headers["content-type"] !== "application/json"
      )
        return send(403, { error: "Invalid origin or method" });
      const chunks = [];
      let size = 0;
      for await (const chunk of req) {
        size += chunk.length;
        if (size > 32768) return send(413, { error: "Order too large" });
        chunks.push(chunk);
      }
      const d = JSON.parse(Buffer.concat(chunks).toString());
      const token = req.headers["x-preview"];
      const staff = token === admin;
      if (staff && d.action === "qr") {
        const session = (await store.command(true, token, { action: "view" })).sessions[
          d.table
        ];
        if (!session?.token || session.expires <= Date.now())
          return send(409, { error: "Assign this table first" });
        const link = origin + "/#guest=" + session.token;
        return send(200, {
          link,
          image: await QRCode.toDataURL(link, { margin: 3, width: 240 }),
        });
      }
      send(200, await store.command(staff, token, d));
    } catch (e) {
      send(e.status ?? 400, {
        error: e.status ? e.message : "Could not process request",
      });
    }
  });
  server.on("close", () => store.close());
  return { server, admin };
}
if (
  process.argv[1] &&
  import.meta.url === pathToFileURL(process.argv[1]).href
) {
  const dir=process.env.TAUKEI_LAB_DIR;
  const { server, admin } = dir ? preview(undefined,gateway(dir,Number(process.env.API_PORT))) : preview();
  server.listen(5198, "127.0.0.1", () =>
    console.log("Local staff preview http://127.0.0.1:5198/#staff=" + admin),
  );
}
