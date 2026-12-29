import {checkGuestProduction, normalizedNodeEnv, validStationAddress} from "./config";
import {guestPage,guestScript} from "./guest-page";
// Separate loopback process. The guest HTTPS virtual host must never proxy staff paths.
import {createServer} from "node:http";
import {createHash} from "node:crypto";
import {Pool} from "pg";

// Kept outside database backups. Rotate before reopening a restored guest service.
const generation=process.env.GUEST_LINK_GENERATION;
if(!generation || !/^[0-9a-f]{64}$/.test(generation))throw Error("Missing guest link generation");
const host=process.env.GUEST_HOST;
const site=process.env.INSTALLATION_ID;
const url=process.env.GUEST_DATABASE_URL;
if(!host || !site || !validStationAddress(site,host) || !url ||
   new URL(url).username!=="taukei_guest") throw Error("Missing guest configuration");
normalizedNodeEnv(process.env);
checkGuestProduction(process.env,site,host);
const port=Number(process.env.GUEST_PORT??14352);
if(!Number.isInteger(port) || port<1 || port>65535) throw Error("Invalid guest port");
const pool=new Pool({connectionString:url,max:4,connectionTimeoutMillis:2000,statement_timeout:2000});
pool.on("error",()=>console.error("Guest database disconnected"));
const server=createServer(async(req,res)=>{
  res.setHeader("X-Content-Type-Options","nosniff");
  res.setHeader("Cache-Control","no-store");
  res.setHeader("Content-Type","application/json");
  res.setHeader("Referrer-Policy","no-referrer");
  const deny=()=>{res.writeHead(404);res.end("{}");};
  const origin=(req.headers.host??"").trim().toLowerCase();
  if((origin!==host && origin!==host+":443") || req.headers.cookie!==undefined || req.headers.authorization!==undefined) return deny();
  if(req.method==="GET" && (req.url==="/" || req.url==="/menu.js")){
    res.setHeader("Content-Security-Policy","default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'");
    res.setHeader("Content-Type",req.url==="/"?"text/html; charset=utf-8":"text/javascript; charset=utf-8");
    res.end(req.url==="/"?guestPage:guestScript);
    return;
  }
  const token=req.headers["x-table-session"];
  const contentLength=req.headers["content-length"];
  if(req.method!=="POST" || req.url!=="/menu" ||
    req.headers["transfer-encoding"] || (contentLength!==undefined && contentLength!=="0") ||
    typeof token!=="string" || !/^[a-f0-9]{64}$/.test(token)) return deny();
  try {
    const digest=createHash("sha256").update(generation+token).digest();
    const {rows}=await pool.query("SELECT public.guest_menu($1,$2,$3) AS menu WHERE current_user='taukei_guest'",[site,host,digest]);
    if(!rows[0]?.menu)return deny();
    res.end(JSON.stringify(rows[0].menu));
  } catch(error) {
    const code=(error as {code?:unknown})?.code;
    console.error("Guest menu lookup unavailable",typeof code==="string"&&/^[A-Z0-9_]{1,32}$/.test(code)?code:"unknown");
    res.writeHead(503);res.end("{}");
  }
});
server.listen(port,"127.0.0.1",()=>console.log("guest_started"));
