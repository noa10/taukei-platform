import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { token } from "./token.mjs";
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
if (args[0] === "kitchen-token") {
  console.log(token(env.JWT_KEY, site, "staff-kitchen-a", 2));
} else if (args[0] === "token") {
  console.log(token(env.JWT_KEY, site, undefined, 2));
} else {
  execFileSync("docker",["compose","-p",`taukei-smoke-${site}`,"-f","infrastructure/docker/compose.yaml","--env-file",file,...args],{stdio:"inherit",env:{...process.env,...env}});
}
