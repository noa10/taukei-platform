import { execFileSync } from "node:child_process";
import { randomBytes, createHmac } from "node:crypto";
import { existsSync, mkdirSync, writeFileSync, readFileSync } from "node:fs";
import { parseEnv } from "node:util";

const [, , site, ...args] = process.argv;
if (!["a","b"].includes(site)) throw Error("Use a or b");
const file = `.runtime/${site}.env`;
const key = () => randomBytes(32).toString("hex");
if (!existsSync(file)) {
  if (args[0] !== "up") throw Error("Start the site first");
  mkdirSync(".runtime", {recursive:true});
  writeFileSync(file, `SITE=${site}\nAPI_PORT=${site==="a"?3101:3102}\nOWNER_PASSWORD=${key()}\nAPP_PASSWORD=${key()}\nJWT_KEY=${key()}\n`, {flag:"wx",mode:0o600});
}
const env = parseEnv(readFileSync(file,"utf8"));
if (args[0] === "token") {
  const encode = value => Buffer.from(JSON.stringify(value)).toString("base64url");
  const now = Math.floor(Date.now()/1000);
  const data = encode({alg:"HS256",typ:"JWT"})+"."+encode({
    sub:"staff-cashier-a",iss:"taukei-local-auth",aud:"taukei-api",sv:1,iat:now,exp:now+3600
  });
  console.log(data+"."+createHmac("sha256",env.JWT_KEY).update(data).digest("base64url"));
} else {
  execFileSync("docker",["compose","-p",`taukei-smoke-${site}`,"-f","infrastructure/docker/compose.yaml","--env-file",file,...args],{stdio:"inherit",env:{...process.env,...env}});
}
