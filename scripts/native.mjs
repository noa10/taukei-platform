import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { appendFileSync, existsSync, mkdtempSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { smoke } from "./smoke.mjs";
import { token } from "./token.mjs";

const host = "127.0.0.1";
const secret = () => randomBytes(32).toString("hex");
const command = process.argv[2];
assert.ok(["doctor","smoke","up"].includes(command),"Use doctor, smoke or up");
assert.ok(Number(process.versions.node.split(".")[0]) >= 24);
assert.ok(process.env.TAUKEI_PG_BIN,"Set TAUKEI_PG_BIN to the PostgreSQL bin directory");
const bin = realpathSync(process.env.TAUKEI_PG_BIN);
const tool = name => join(bin,name+(process.platform==="win32"?".exe":""));
const env = Object.fromEntries(Object.entries(process.env).filter(([name])=>!/^PG|^TAUKEI_|^AUTH_/i.test(name)));
const versions = new Set();
console.log("Node",process.version,"PostgreSQL tools",bin);
for (const name of ["postgres","initdb","pg_ctl","psql"]) {
  const version = execFileSync(tool(name),["--version"],{env,encoding:"utf8"}).trim();
  console.log(version);
  versions.add(version.match(/PostgreSQL\) (\S+)/)?.[1]);
}
assert.equal(versions.size,1,"Mixed PostgreSQL versions");
assert.match([...versions][0],/^(17|18|19)(\.|beta|rc)/);
for (const port of [55431,55432,3101,3102]) {
  const probe = createServer().listen(port,host);
  await once(probe,"listening");
  probe.close();
  await once(probe,"close");
}
for (const entry of ["main","worker"]) assert.ok(existsSync(`apps/api/dist/${entry}.js`),"Run pnpm build");
if (command==="doctor") process.exit(0);

const sites = {};
const children = [];
const stop = new AbortController();
let interrupted = false;
for (const signal of ["SIGINT","SIGTERM"]) process.on(signal,()=>{
  interrupted = true;
  stop.abort();
});

function startSite(site,port,apiPort) {
  const root = mkdtempSync(join(tmpdir(),`taukei-${site}-`));
  console.log(site,"disposable directory",root);
  const data = join(root,"data");
  const password = join(root,"owner");
  const heartbeat = join(root,"poll");
  const owner = secret();
  const app = secret();
  const jwt = secret();
  const ctl = action => execFileSync(tool("pg_ctl"),["-D",data,"-w","-l",join(root,"postgres.log"),action],{env});
  const state = sites[site] = {root,data,ctl,heartbeat,events:"",token:token(jwt),apiPort};
  writeFileSync(password,owner+"\n",{mode:0o600,flag:"wx"});
  execFileSync(tool("initdb"),["-D",data,"-U","postgres","--auth=scram-sha-256",
    "--pwfile="+password,"--encoding=UTF8","--locale=C"],{env});
  rmSync(password);
  appendFileSync(join(data,"postgresql.conf"),`\nport=${port}\nlisten_addresses='${host}'\nunix_socket_directories=''\n`);
  ctl("start");
  state.started = true;
  function query(input,user="postgres",database="taukei") {
    return execFileSync(tool("psql"),["-XqAtw","-v","ON_ERROR_STOP=1","-h",host,"-p",String(port),"-U",user,"-d",database],{
      input,encoding:"utf8",env:{...env,PGPASSWORD:user==="postgres"?owner:app}
    }).trim();
  }
  assert.equal(realpathSync(query("SHOW data_directory","postgres","postgres")),realpathSync(data));
  query("CREATE DATABASE taukei","postgres","postgres");
  query(`\\i db/bootstrap/00-runtime-role.sql
    ALTER ROLE taukei_app PASSWORD '${app}';
    REVOKE TEMP ON DATABASE taukei FROM PUBLIC;
    REVOKE CREATE ON SCHEMA public FROM PUBLIC;
    \\i db/migrations/0001_sales_authority.sql`);
  const target = query(`SELECT current_database(),current_user,inet_server_port(),rolsuper,rolcreatedb,rolcreaterole,
    has_table_privilege('payments','INSERT,UPDATE,DELETE') FROM pg_roles WHERE rolname=current_user`,"taukei_app");
  assert.equal(target,`taukei|taukei_app|${port}|f|f|f|f`);
  console.log(site,"pre-seed target",target);
  query("\\i db/seeds/0001_synthetic.sql");
  state.query = query;
  for (const entry of ["main","worker"]) {
    const child = spawn(process.execPath,[`apps/api/dist/${entry}.js`],{
      stdio:["ignore","pipe","inherit"],env:{...env,NODE_ENV:"development",
        PORT:String(apiPort),API_HOST:host,INSTALLATION_ID:site,BRAND_NAME:`Synthetic ${site}`,
        DATABASE_URL:`postgres://taukei_app:${app}@${host}:${port}/taukei`,
        WORKER_ID:`worker-${site}`,WORKER_HEARTBEAT:heartbeat,AUTH_JWT_SECRET:entry==="main"?jwt:""}
    });
    children.push(child);
    child.stdout.on("data",chunk=>{
      if (entry==="worker") state.events = (state.events+chunk).slice(-65536);
    });
    child.once("exit",()=>stop.abort());
    child.once("error",()=>stop.abort());
  }
}

async function ready(site) {
  const {heartbeat,apiPort} = sites[site];
  for (let attempt=0;attempt<120;attempt++) {
    stop.signal.throwIfAborted();
    const response = await fetch(`http://${host}:${apiPort}/api/v1/health/ready`,{signal:AbortSignal.timeout(1000)}).catch(()=>null);
    if (response?.ok && existsSync(heartbeat) && Date.now()-statSync(heartbeat).mtimeMs<5000) {
      assert.equal((await response.json()).installationId,site);
      return;
    }
    await delay(250);
  }
  throw Error(`Readiness timeout for ${site}`);
}

try {
  startSite("a",55431,3101);
  startSite("b",55432,3102);
  await Promise.all(["a","b"].map(ready));
  const results = await smoke((site,input)=>sites[site].query(input),{a:sites.a.token,b:sites.b.token});
  for (const [index,site] of ["a","b"].entries()) {
    const job = sites[site].query(`SELECT job_id FROM outbox_events WHERE order_id='${results[index].orderId}'`);
    assert.ok(job && sites[site].events.includes(JSON.stringify(job)));
    assert.ok(!sites[site==="a"?"b":"a"].events.includes(JSON.stringify(job)));
    await ready(site);
  }
  console.log("Native A/B passed including job isolation, post-commit loss and SQL reconciliation");
  if (command==="up") {
    for (const state of Object.values(sites)) {
      writeFileSync(join(state.root,"cashier.token"),state.token,{flag:"wx",mode:0o600});
    }
    console.log("Keep this terminal open. Press Ctrl+C to stop and remove both disposable installations.");
    if (!stop.signal.aborted) await once(stop.signal,"abort");
    if (!interrupted) throw Error("Native child exited");
  }
} finally {
  await Promise.all(children.map(async child=>{
    if (!child.pid || child.exitCode!==null || child.signalCode!==null) return;
    const closed = once(child,"close");
    child.kill();
    await closed;
  }));
  for (const state of Object.values(sites)) {
    try {
      if (state.started) state.ctl("stop");
      assert.ok(!existsSync(join(state.data,"postmaster.pid")));
      rmSync(state.root,{recursive:true,maxRetries:5});
      console.log("Removed",state.root);
    } catch (error) {
      process.exitCode = 1;
      console.error("Inspect retained directory",state.root,error.message);
    }
  }
}
