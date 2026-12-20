import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { appendFileSync, closeSync, existsSync, lstatSync, mkdtempSync, openSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { connect, createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { authChecks } from "./auth-checks.mjs";
import { smoke } from "./smoke.mjs";
import { retryChecks } from "./retry-checks.mjs";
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

function samePath(left,right) {
  let leftReal, rightReal;
  try {
    leftReal = realpathSync(left);
    rightReal = realpathSync(right);
  } catch {
    return false;
  }
  return process.platform === "win32"
    ? leftReal.toLowerCase() === rightReal.toLowerCase()
    : leftReal === rightReal;
}

function pathIdentity(path) {
  const link = lstatSync(path);
  if (link.isSymbolicLink() || !link.isDirectory()) throw Error(`Refusing link, junction or non-directory at ${path}`);
  const stat = statSync(path,{bigint:true});
  return {real:realpathSync(path),dev:stat.dev.toString(),ino:stat.ino.toString(),birthtimeNs:stat.birthtimeNs.toString()};
}

function sameIdentity(left,right) {
  return samePath(left.real,right.real) && left.dev === right.dev && left.ino === right.ino && left.birthtimeNs === right.birthtimeNs;
}

function parsePositiveInteger(value,label) {
  if (typeof value !== "string" || !/^[1-9]\d*$/.test(value)) throw Error(`Invalid ${label}: ${value}`);
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed)) throw Error(`Invalid ${label}: ${value}`);
  return parsed;
}

function normalizeDirectoryName(value) {
  if (typeof value !== "string" || !value || !isAbsolute(value)) return null;
  const normalized = resolve(value);
  const trimmed = normalized.length > 3 ? normalized.replace(/[\\/]+$/,"") : normalized;
  return process.platform === "win32" ? trimmed.toLowerCase() : trimmed;
}

function sameDirectoryName(left,right) {
  const leftName = normalizeDirectoryName(left);
  const rightName = normalizeDirectoryName(right);
  return leftName !== null && leftName === rightName;
}

function parseWindowsCommandLine(commandLine) {
  if (typeof commandLine !== "string" || !commandLine) return null;
  const args = [];
  let index = 0;
  while (index < commandLine.length) {
    while (index < commandLine.length && /\s/.test(commandLine[index])) index++;
    if (index >= commandLine.length) break;
    let token = "";
    let quoted = false;
    while (index < commandLine.length) {
      const char = commandLine[index];
      if (char === "\\") {
        let slashes = 0;
        while (index < commandLine.length && commandLine[index] === "\\") {
          slashes++;
          index++;
        }
        if (index < commandLine.length && commandLine[index] === "\"") {
          token += "\\".repeat(Math.floor(slashes / 2));
          if (slashes % 2 === 0) quoted = !quoted;
          else token += "\"";
          index++;
        } else {
          token += "\\".repeat(slashes);
        }
      } else if (char === "\"") {
        if (quoted && commandLine[index + 1] === "\"") {
          token += "\"";
          index += 2;
        } else {
          quoted = !quoted;
          index++;
        }
      } else if (!quoted && /\s/.test(char)) {
        break;
      } else {
        token += char;
        index++;
      }
    }
    if (quoted) return null;
    args.push(token);
    while (index < commandLine.length && /\s/.test(commandLine[index])) index++;
  }
  return args;
}

function commandLineDataDir(commandLine) {
  const args = parseWindowsCommandLine(commandLine);
  if (!args) return null;
  const values = [];
  for (let index = 0; index < args.length; index++) {
    const arg = args[index];
    if (arg === "-D") {
      if (index + 1 >= args.length) return null;
      values.push(args[++index]);
    } else if (arg.startsWith("-D") && arg.length > 2 && !/\s/.test(arg[2])) {
      values.push(arg.slice(2));
    }
  }
  return values.length === 1 && values[0] ? values[0] : null;
}

function windowsPowerShell(childEnv) {
  const key = Object.keys(childEnv).find(key => key.toLowerCase() === "systemroot");
  const systemRoot = key ? childEnv[key] : "C:\\Windows";
  return join(systemRoot,"System32","WindowsPowerShell","v1.0","powershell.exe");
}

function parseWindowsProcessOutput(output,label) {
  if (typeof output !== "string") throw Error(`Unreadable ${label}: missing response`);
  const text = output.replace(/^\uFEFF/,"").trim();
  if (!text) throw Error(`Unreadable ${label}: empty response`);
  try {
    return JSON.parse(text);
  } catch (error) {
    throw Error(`Unreadable or partial ${label}: ${error.message}`);
  }
}

function parseWindowsProcessRecord(item,label) {
  if (!item || typeof item !== "object" || Array.isArray(item)) {
    throw Error(`Unreadable ${label}: invalid process record`);
  }
  const pid = Number(item.ProcessId);
  const creationMs = typeof item.CreationMs === "number" ? item.CreationMs : Number(item.CreationMs);
  return {
    pid:Number.isInteger(pid) && pid > 0 ? pid : item.ProcessId,
    executable:typeof item.ExecutablePath === "string" ? item.ExecutablePath : null,
    commandLine:typeof item.CommandLine === "string" ? item.CommandLine : null,
    creationMs:Number.isFinite(creationMs) && creationMs > 0 ? creationMs : item.CreationMs
  };
}

function parseWindowsProcessInfo(output,pid) {
  const label = `Windows process query for pid ${pid}`;
  const parsed = parseWindowsProcessOutput(output,label);
  if (parsed === null) return null;
  if (Array.isArray(parsed)) throw Error(`Unreadable ${label}: expected one process or null`);
  const info = parseWindowsProcessRecord(parsed,label);
  if (info.pid !== Number(pid)) throw Error(`Windows process query mismatch for pid ${pid}: returned ${info.pid}`);
  return info;
}

function parseWindowsProcesses(output) {
  const label = "Windows process enumeration";
  const parsed = parseWindowsProcessOutput(output,label);
  if (!Array.isArray(parsed)) throw Error(`Unreadable ${label}: expected an array`);
  return parsed.map(item => parseWindowsProcessRecord(item,label));
}

function strictSamePath(left,right,label) {
  let leftReal;
  let rightReal;
  try {
    leftReal = realpathSync(left);
  } catch (error) {
    throw Error(`Unreadable ${label} path ${left}: ${error.code ?? error.message}`);
  }
  try {
    rightReal = realpathSync(right);
  } catch (error) {
    throw Error(`Unreadable recorded path ${right}: ${error.code ?? error.message}`);
  }
  return process.platform === "win32"
    ? leftReal.toLowerCase() === rightReal.toLowerCase()
    : leftReal === rightReal;
}

function windowsProcessInfo(pid,childEnv,timeoutMs=15_000) {
  const script = `[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false); $p = Get-CimInstance Win32_Process -Filter 'ProcessId = ${Number(pid)}' -ErrorAction Stop | Select-Object -First 1; if ($p) { [pscustomobject]@{ ProcessId = [int]$p.ProcessId; ExecutablePath = $p.ExecutablePath; CommandLine = $p.CommandLine; CreationMs = ([DateTimeOffset]$p.CreationDate).ToUnixTimeMilliseconds() } | ConvertTo-Json -Compress } else { 'null' }`;
  try {
    const output = execFileSync(windowsPowerShell(childEnv),["-NoProfile","-NonInteractive","-Command",script],{
      env:childEnv,encoding:"utf8",timeout:timeoutMs,killSignal:"SIGKILL",windowsHide:true
    });
    return parseWindowsProcessInfo(output,pid);
  } catch (error) {
    const failure = Error(`Windows process query failed for pid ${pid}: ${error.code ?? error.message}`);
    failure.code = error.code;
    throw failure;
  }
}

function processMatchesPostmaster(info,state,startMs) {
  if (!info || !Number.isInteger(info.pid) || info.pid <= 0) return false;
  if (!info.executable || !samePath(info.executable,state.postgresExe)) return false;
  const data = commandLineDataDir(info.commandLine);
  if (!data || !sameDirectoryName(data,state.data)) return false;
  if (!Number.isFinite(info.creationMs) || info.creationMs <= 0) return false;
  if (startMs !== null) {
    if (!Number.isFinite(startMs) || startMs <= 0) return false;
    const delta = info.creationMs - startMs;
    if (delta < -30_000 || delta > 2_000) return false;
  }
  return true;
}

function isPostgresAuxiliaryCommandLine(commandLine) {
  const args = parseWindowsCommandLine(commandLine);
  return Array.isArray(args) && args.some(arg => arg === "--forkchild" || arg.startsWith("--forkchild="));
}

function matchingPostmasters(state,childEnv,timeoutMs=15_000) {
  const script = `[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false); $items = @(); foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name = 'postgres.exe'" -ErrorAction Stop | Select-Object ProcessId,ExecutablePath,CommandLine,CreationDate)) { $items += [pscustomobject]@{ ProcessId = [int]$p.ProcessId; ExecutablePath = $p.ExecutablePath; CommandLine = $p.CommandLine; CreationMs = ([DateTimeOffset]$p.CreationDate).ToUnixTimeMilliseconds() } }; if ($items.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $items -Compress }`;
  let records;
  try {
    const output = execFileSync(windowsPowerShell(childEnv),["-NoProfile","-NonInteractive","-Command",script],{
      env:childEnv,encoding:"utf8",timeout:timeoutMs,killSignal:"SIGKILL",windowsHide:true
    });
    records = parseWindowsProcesses(output);
  } catch (error) {
    const failure = Error(`Windows process enumeration failed: ${error.code ?? error.message}`);
    failure.code = error.code;
    throw failure;
  }
  const matches = [];
  for (const info of records) {
    if (!Number.isInteger(info.pid) || info.pid <= 0 || !Number.isFinite(info.creationMs) || info.creationMs <= 0) {
      throw Error(`Invalid postmaster process metadata: pid=${info.pid} creation=${info.creationMs}`);
    }
    if (!info.executable) throw Error(`Unreadable postmaster executable for pid ${info.pid}`);
    if (!strictSamePath(info.executable,state.postgresExe,`postmaster executable for pid ${info.pid}`)) continue;
    if (typeof info.commandLine !== "string" || !info.commandLine) {
      throw Error(`Unreadable postmaster command line for pid ${info.pid}`);
    }
    if (isPostgresAuxiliaryCommandLine(info.commandLine)) continue;
    const data = commandLineDataDir(info.commandLine);
    if (!data) throw Error(`Unreadable postmaster command line for pid ${info.pid}`);
    if (!sameDirectoryName(data,state.data)) continue;
    matches.push(info);
  }
  return matches;
}

function readPidFileIdentity(state) {
  const pidFile = join(state.data,"postmaster.pid");
  if (!existsSync(pidFile)) return null;
  const lines = readFileSync(pidFile,"utf8").split(/\r?\n/);
  const pid = parsePositiveInteger(lines[0],"postmaster pid");
  const data = lines[1] ?? "";
  const start = parsePositiveInteger(lines[2],"postmaster start time");
  const port = parsePositiveInteger(lines[3],"postmaster port");
  if (!data || port !== state.port || !samePath(data,state.data)) {
    throw Error(`Unverified postmaster.pid ${pidFile}: pid=${lines[0]} data=${data} start=${lines[2]} port=${lines[3]}`);
  }
  return {pidFile,pid,data,start,startMs:start*1000,port};
}

function postmasterIdentity(state,childEnv) {
  const recorded = readPidFileIdentity(state);
  if (!recorded) return null;
  const live = windowsProcessInfo(recorded.pid,childEnv);
  if (!live) throw Error(`Stale postmaster.pid ${recorded.pidFile}: pid ${recorded.pid} is not running`);
  const commandLineData = commandLineDataDir(live.commandLine);
  if (!processMatchesPostmaster(live,state,recorded.startMs)) {
    throw Error(`Unverified postmaster process ${recorded.pid}: executable=${live.executable} data=${commandLineData} creation=${live.creationMs}`);
  }
  return {...recorded,creationMs:live.creationMs,executable:live.executable,commandLine:live.commandLine,commandLineData};
}

function verifyRecordedPostmaster(state,childEnv) {
  const expected = state.postmaster;
  if (!expected) throw Error(`No recorded postmaster ownership for ${state.data}`);
  const current = postmasterIdentity(state,childEnv);
  if (!current) throw Error(`Verified postmaster.pid is missing for pid ${expected.pid}`);
  const mismatches = [];
  if (current.pid !== expected.pid) mismatches.push(`pid ${current.pid} != ${expected.pid}`);
  if (current.start !== expected.start) mismatches.push(`pidfile start ${current.start} != ${expected.start}`);
  if (current.creationMs !== expected.creationMs) mismatches.push(`process creation ${current.creationMs} != ${expected.creationMs}`);
  if (current.port !== expected.port || current.port !== state.port) mismatches.push(`port ${current.port} != ${expected.port}`);
  if (!expected.executable || !samePath(current.executable,expected.executable) || !samePath(current.executable,state.postgresExe)) mismatches.push("executable changed");
  if (!expected.commandLineData || !current.commandLineData || !sameDirectoryName(current.commandLineData,expected.commandLineData) || !sameDirectoryName(current.commandLineData,state.data)) mismatches.push("parsed -D directory changed");
  if (!expected.data || !samePath(current.data,expected.data) || !samePath(current.data,state.data)) mismatches.push("pidfile data directory changed");
  if (mismatches.length) throw Error(`Postmaster ownership changed: ${mismatches.join("; ")}`);
  return current;
}

function verifyPidFileMatches(state,identity) {
  if (!identity) throw Error(`No verified postmaster identity before stop for ${state.data}`);
  const current = readPidFileIdentity(state);
  if (!current) throw Error(`postmaster.pid disappeared before stop: ${join(state.data,"postmaster.pid")}`);
  const mismatches = [];
  if (current.pid !== identity.pid) mismatches.push(`pid ${current.pid} != ${identity.pid}`);
  if (current.start !== identity.start) mismatches.push(`pidfile start ${current.start} != ${identity.start}`);
  if (current.port !== identity.port || current.port !== state.port) mismatches.push(`port ${current.port} != ${identity.port}`);
  if (!identity.data || !samePath(current.data,identity.data) || !samePath(current.data,state.data)) mismatches.push("data directory changed");
  if (mismatches.length) throw Error(`Postmaster pidfile changed before stop: ${mismatches.join("; ")}`);
  return current;
}

function assertRecordedPidNotRunning(state,childEnv,timeoutMs,label) {
  const expected = state.postmaster;
  if (!expected) return;
  if (!Number.isInteger(expected.pid) || expected.pid <= 0 || !Number.isInteger(expected.start) || expected.start <= 0 || !Number.isFinite(expected.creationMs) || expected.creationMs <= 0) {
    throw Error(`Invalid recorded postmaster ownership for ${state.data}`);
  }
  const live = windowsProcessInfo(expected.pid,childEnv,timeoutMs);
  if (!live) return;
  if (!Number.isFinite(live.creationMs) || live.creationMs <= 0) {
    throw Error(`Invalid process metadata for recorded postmaster pid ${expected.pid}: creation=${live.creationMs}`);
  }
  if (!live.executable || typeof live.commandLine !== "string" || !live.commandLine) {
    throw Error(`Incomplete process metadata for recorded postmaster pid ${expected.pid}`);
  }
  if (live.creationMs === expected.creationMs || processMatchesPostmaster(live,state,expected.start*1000)) {
    throw Error(`recorded postmaster pid ${expected.pid} is still running${label}`);
  }
}

function listenerGone(port,timeoutMs=1000) {
  return new Promise(resolve => {
    const socket = connect({host,port});
    let settled = false;
    const finish = result => {
      if (settled) return;
      settled = true;
      socket.destroy();
      resolve(result);
    };
    socket.setTimeout(Math.max(1,Math.floor(timeoutMs)),()=>finish(false));
    socket.once("connect",()=>finish(false));
    socket.once("error",error=>finish(error.code === "ECONNREFUSED"));
  });
}

function processExists(pid) {
  try {
    process.kill(pid,0);
    return true;
  } catch (error) {
    return error.code !== "ESRCH";
  }
}

async function waitForClusterGone(state,identity,childEnv) {
  const deadline = performance.now() + 15_000;
  const remaining = () => Math.floor(deadline - performance.now());
  let alive = true;
  let detail = "no probe completed";
  while (remaining() > 0) {
    if (alive) {
      if (!processExists(identity.pid)) alive = false;
      else {
        const before = remaining();
        if (before <= 0) break;
        let live;
        try {
          live = windowsProcessInfo(identity.pid,childEnv,Math.max(1,Math.min(15_000,before)));
        } catch (error) {
          if (error.code === "ETIMEDOUT" && remaining() <= 0) {
            detail = `${detail}; process query timed out at shutdown deadline`;
            break;
          }
          throw error;
        }
        if (remaining() <= 0) {
          detail = `${detail}; process query returned after shutdown deadline`;
          break;
        }
        if (!live) alive = false;
        else {
          if (!Number.isFinite(live.creationMs) || live.creationMs <= 0) {
            throw Error(`Invalid process metadata for postmaster pid ${identity.pid}: creation=${live.creationMs}`);
          }
          if (!live.executable || typeof live.commandLine !== "string" || !live.commandLine) {
            throw Error(`Incomplete process metadata for postmaster pid ${identity.pid}`);
          }
          alive = processMatchesPostmaster(live,state,identity.start*1000);
        }
      }
    }
    const beforeListener = remaining();
    if (beforeListener <= 0) break;
    const gone = await listenerGone(state.port,Math.max(1,Math.min(1000,beforeListener)));
    if (remaining() <= 0) {
      detail = `${detail}; listener probe returned after shutdown deadline`;
      break;
    }
    const pidFileGone = !existsSync(join(state.data,"postmaster.pid"));
    if (!alive && gone && pidFileGone) {
      const beforeEnum = remaining();
      if (beforeEnum <= 0) break;
      let matches;
      try {
        matches = matchingPostmasters(state,childEnv,Math.max(1,Math.min(15_000,beforeEnum)));
      } catch (error) {
        if (error.code === "ETIMEDOUT" && remaining() <= 0) {
          detail = `${detail}; process enumeration timed out at shutdown deadline`;
          break;
        }
        throw error;
      }
      if (remaining() <= 0) {
        detail = `${detail}; process enumeration returned after shutdown deadline`;
        break;
      }
      if (matches.length === 0) return;
      detail = `matching postmaster pid ${matches.map(match => match.pid).join(",")}`;
    } else {
      detail = `pid ${identity.pid} ${alive ? "alive" : "gone"}, port ${state.port} ${gone ? "free" : "busy"}, postmaster.pid ${pidFileGone ? "gone" : "present"}`;
    }
    const pause = Math.min(200,remaining());
    if (pause <= 0) break;
    await delay(pause);
  }
  throw Error(`Windows cluster still present for ${state.root}: ${detail}`);
}

async function verifyClusterBeforeDelete(state,childEnv) {
  const deadline = performance.now() + 15_000;
  const remaining = () => Math.floor(deadline - performance.now());
  if (existsSync(join(state.data,"postmaster.pid"))) {
    throw Error(`postmaster.pid present before deletion: ${join(state.data,"postmaster.pid")}`);
  }
  if (state.postmaster) {
    const before = remaining();
    if (before <= 0) throw Error("shutdown deadline elapsed before deletion process query");
    assertRecordedPidNotRunning(state,childEnv,Math.max(1,Math.min(15_000,before))," before deletion");
    if (remaining() <= 0) throw Error("process query returned after shutdown deadline before deletion");
  }
  const beforeEnum = remaining();
  if (beforeEnum <= 0) throw Error("shutdown deadline elapsed before deletion enumeration");
  const matches = matchingPostmasters(state,childEnv,Math.max(1,Math.min(15_000,beforeEnum)));
  if (remaining() <= 0) throw Error("process enumeration returned after shutdown deadline before deletion");
  if (matches.length) throw Error(`postmaster pid ${matches.map(match => match.pid).join(",")} still running before deletion`);
  const beforeListener = remaining();
  if (beforeListener <= 0) throw Error("shutdown deadline elapsed before deletion listener probe");
  const gone = await listenerGone(state.port,Math.max(1,Math.min(1000,beforeListener)));
  if (remaining() <= 0) throw Error("listener probe returned after shutdown deadline before deletion");
  if (!gone) throw Error(`port ${state.port} still busy before deletion`);
  if (existsSync(join(state.data,"postmaster.pid"))) {
    throw Error(`postmaster.pid reappeared before deletion: ${join(state.data,"postmaster.pid")}`);
  }
}

function startWindowsCluster(site,state,pgCtl,childEnv) {
  const startLog = join(state.root,"pg_ctl-start.log");
  const started = Date.now();
  console.log(site,"phase pg_ctl launch",`port=${state.port}`,`log=${startLog}`);
  const logFd = openSync(startLog,"w");
  state.launchAttempted = true;
  state.launchChildCreated = null;
  try {
    execFileSync(pgCtl,["-D",state.data,"-w","-l",join(state.root,"postgres.log"),"-t","30","start"],{
      env:childEnv,
      stdio:["ignore",logFd,logFd],
      timeout:40_000,
      killSignal:"SIGKILL",
      windowsHide:true
    });
    state.launchChildCreated = true;
    state.launchOutcome = "returned";
  } catch (error) {
    const elapsed = Date.now() - started;
    if (error.pid === 0) state.launchChildCreated = false;
    else if (Number.isInteger(error.pid) && error.pid > 0) state.launchChildCreated = true;
    else state.launchChildCreated = null;
    if (error.code === "ETIMEDOUT") {
      state.launchOutcome = "timeout";
      throw Error(`${site} pg_ctl start timed out after ${elapsed}ms; log ${startLog}`);
    }
    if (Number.isInteger(error.status)) {
      state.launchOutcome = "nonzero";
      throw Error(`${site} pg_ctl start exited ${error.status} after ${elapsed}ms; log ${startLog}`);
    }
    state.launchOutcome = "spawn-error";
    throw Error(`${site} pg_ctl start launch error ${error.code ?? error.message} after ${elapsed}ms; log ${startLog}`);
  } finally {
    closeSync(logFd);
  }
  console.log(site,"phase pg_ctl return",`${Date.now() - started}ms`);
  const identity = postmasterIdentity(state,childEnv);
  assert.ok(identity,`${site} pg_ctl start returned without verified ${join(state.data,"postmaster.pid")}`);
  state.postmaster = identity;
  state.pid = identity.pid;
}

function stopWindowsCluster(state,pgCtl,childEnv) {
  const started = Date.now();
  let output = "";
  try {
    output = execFileSync(pgCtl,["-D",state.data,"-w","-l",join(state.root,"postgres.log"),"-t","30","stop"],{
      env:childEnv,
      encoding:"utf8",
      timeout:40_000,
      killSignal:"SIGKILL",
      windowsHide:true
    }).trim();
  } catch (error) {
    const elapsed = Date.now() - started;
    const detail = Number.isInteger(error.status) ? `exit ${error.status}` : error.code ?? error.message;
    throw Error(`pg_ctl stop failed (${detail}) after ${elapsed}ms; log ${join(state.root,"postgres.log")}`);
  }
  console.log("cleanup pg_ctl stop return",`${Date.now() - started}ms`,output || "ok");
}

function verifyWindowsPathIdentities(state) {
  const parentPath = state.parent ?? dirname(state.root);
  if (!state.parentIdentity) throw Error(`Missing original parent directory identity for ${parentPath}`);
  if (!state.rootIdentity) throw Error(`Missing original directory identity for ${state.root}`);
  if (!state.dataIdentity) throw Error(`Missing original data directory identity for ${state.data}`);
  const parent = pathIdentity(parentPath);
  if (!sameIdentity(parent,state.parentIdentity)) throw Error(`Temp parent directory was replaced: ${parentPath}`);
  if (!sameDirectoryName(dirname(state.root),parentPath)) throw Error(`Temp directory is outside recorded parent: ${state.root}`);
  const root = pathIdentity(state.root);
  if (!sameIdentity(root,state.rootIdentity)) throw Error(`Temp directory was replaced: ${state.root}`);
  if (!sameDirectoryName(dirname(state.data),state.root)) throw Error(`Data directory is outside temp directory: ${state.data}`);
  const data = pathIdentity(state.data);
  if (!sameIdentity(data,state.dataIdentity)) throw Error(`Data directory was replaced: ${state.data}`);
}

function scanWindowsTempTree(state) {
  const scan = path => {
    for (const entry of readdirSync(path)) {
      const child = join(path,entry);
      const link = lstatSync(child);
      if (link.isSymbolicLink()) throw Error(`Refusing link or junction inside temp directory: ${child}`);
      if (link.isDirectory()) scan(child);
    }
  };
  scan(state.root);
}

function verifyWindowsTempTree(state) {
  verifyWindowsPathIdentities(state);
  scanWindowsTempTree(state);
}

async function stopVerifiedWindowsCluster(state,pgCtl,childEnv,{requireRunning=false}={}) {
  verifyWindowsTempTree(state);
  const pidFile = join(state.data,"postmaster.pid");
  if (!existsSync(pidFile)) {
    if (requireRunning) throw Error(`Missing verified postmaster.pid for restart: ${pidFile}`);
    const matches = matchingPostmasters(state,childEnv);
    if (matches.length) throw Error(`postmaster pid ${matches.map(match => match.pid).join(",")} has no verified postmaster.pid`);
    assertRecordedPidNotRunning(state,childEnv,15_000," without verified postmaster.pid");
    if (!(await listenerGone(state.port))) throw Error(`port ${state.port} still busy`);
    return null;
  }
  if (!state.postmaster) throw Error(`postmaster.pid exists without recorded ownership: ${pidFile}`);
  const identity = verifyRecordedPostmaster(state,childEnv);
  console.log("verified live postmaster",`pid=${identity.pid}`,`creation=${identity.creationMs}`,`data=${identity.data}`,`port=${identity.port}`);
  verifyWindowsTempTree(state);
  verifyPidFileMatches(state,identity);
  let stopError = null;
  try {
    stopWindowsCluster(state,pgCtl,childEnv);
  } catch (error) {
    stopError = error;
  }
  let shutdownError = null;
  try {
    await waitForClusterGone(state,identity,childEnv);
  } catch (error) {
    shutdownError = error;
  }
  if (stopError || shutdownError) {
    throw Error([stopError?.message,shutdownError?.message].filter(Boolean).join("; "));
  }
  return identity;
}

function appChildExited(child) {
  return child.exitCode !== null || child.signalCode !== null;
}

function waitForAppChildExit(child,timeoutMs) {
  return new Promise(resolve=>{
    if (appChildExited(child)) return resolve(true);
    let done = false;
    let timer;
    const finish = () => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      child.off("exit",finish);
      resolve(appChildExited(child));
    };
    child.once("exit",finish);
    timer = setTimeout(finish,Math.max(1,timeoutMs));
  });
}

async function stopOneAppChild(child,timeoutMs) {
  const base = {child,pid:child.pid??null,site:child.tkSite??null,role:child.tkEntry??null};
  const result = extra => ({...base,exitCode:child.exitCode,signalCode:child.signalCode,...extra});
  if (!child.pid) return result({confirmed:true,reason:"never-spawned"});
  if (appChildExited(child)) return result({confirmed:true,reason:"already-exited"});
  child.tkExpectedExit = true;
  const killErrors = [];
  const sendKill = signal => {
    try {
      child.kill(signal);
    } catch (error) {
      killErrors.push(`${signal??"SIGTERM"}: ${error.message}`);
    }
  };
  sendKill();
  const graceMs = Math.max(1,Math.floor(timeoutMs*0.6));
  if (await waitForAppChildExit(child,graceMs)) return result({confirmed:true});
  if (!appChildExited(child)) {
    sendKill("SIGKILL");
    if (await waitForAppChildExit(child,Math.max(1,timeoutMs-graceMs))) return result({confirmed:true});
  }
  return result({confirmed:false,reason:"unconfirmed-exit",...(killErrors.length ? {killErrors} : {})});
}

async function stopAppChildren(processes,timeoutMs=5_000) {
  const results = await Promise.all(processes.map(child=>stopOneAppChild(child,timeoutMs)));
  return {
    results,
    confirmed: results.filter(item=>item.confirmed),
    unresolved: results.filter(item=>!item.confirmed)
  };
}

function releaseUnresolvedAppChild(child) {
  let pipesClosed = 0;
  for (const name of ["stdout","stderr"]) {
    const stream = child[name];
    if (!stream || stream.destroyed) continue;
    try {
      stream.destroy();
      pipesClosed++;
    } catch {}
  }
  let unrefCalled = false;
  try {
    if (typeof child.unref === "function") {
      child.unref();
      unrefCalled = true;
    }
  } catch {}
  return {pipesClosed,unrefCalled};
}

async function appShutdownReleaseCheck() {
  const child = spawn(process.execPath,["-e","process.stdout.write('ready\\n'); setInterval(()=>{},1000)"],{
    stdio:["ignore","pipe","pipe"],
    windowsHide:true
  });
  const realKill = child.kill.bind(child);
  const realUnref = child.unref.bind(child);
  let unrefCalls = 0;
  child.tkEntry = "main";
  child.tkSite = "selftest";
  child.tkExpectedExit = false;
  child.kill = () => true;
  child.unref = () => {
    unrefCalls++;
    realUnref();
  };
  try {
    const stopped = await stopOneAppChild(child,100);
    assert.equal(stopped.confirmed,false);
    assert.equal(stopped.exitCode,null);
    assert.equal(stopped.signalCode,null);
    assert.equal(appChildExited(child),false);
    const released = releaseUnresolvedAppChild(child);
    assert.equal(released.pipesClosed,2);
    assert.equal(released.unrefCalled,true);
    assert.equal(unrefCalls,1);
    assert.equal(child.stdout.destroyed,true);
    assert.equal(child.stderr.destroyed,true);
    const result = {
      confirmed:stopped.confirmed,
      exitCode:stopped.exitCode,
      signalCode:stopped.signalCode,
      pipesClosed:released.pipesClosed,
      unrefCalls
    };
    realKill("SIGKILL");
    assert.equal(await waitForAppChildExit(child,3_000),true,"selftest child exit after cleanup");
    return result;
  } finally {
    if (!appChildExited(child)) {
      try {
        realKill("SIGKILL");
      } catch {}
      await waitForAppChildExit(child,3_000).catch(()=>false);
    }
    child.stdout?.destroy();
    child.stderr?.destroy();
  }
}

async function cleanupWindowsState(state,pgCtl,childEnv) {
  try {
    verifyWindowsTempTree(state);
    const pidFile = join(state.data,"postmaster.pid");
    if (existsSync(pidFile)) {
      await stopVerifiedWindowsCluster(state,pgCtl,childEnv);
    } else {
      await stopVerifiedWindowsCluster(state,pgCtl,childEnv);
      const launchNeverStarted = state.launchOutcome === "spawn-error" && state.launchChildCreated === false;
      if (state.launchAttempted && state.launchOutcome !== "returned" && !launchNeverStarted) {
        throw Error(`launch outcome ${state.launchOutcome ?? "unknown"} without verified postmaster.pid`);
      }
      if (state.launchAttempted && state.launchOutcome === "returned" && !state.postmaster) {
        throw Error("launcher returned without verified postmaster");
      }
    }
    verifyWindowsTempTree(state);
    await verifyClusterBeforeDelete(state,childEnv);
    verifyWindowsPathIdentities(state);
    rmSync(state.root,{recursive:true});
    console.log("Removed",state.root);
  } catch (error) {
    if (error.message.startsWith("Windows cleanup unresolved")) throw error;
    throw Error(`Windows cleanup unresolved for ${state.root}: ${error.message}`);
  }
}

function startSite(site,port,apiPort) {
  const postgresExe = process.platform === "win32" ? realpathSync(tool("postgres")) : null;
  const root = mkdtempSync(join(tmpdir(),`taukei-${site}-`));
  const parent = dirname(root);
  console.log(site,"disposable directory",root);
  const data = join(root,"data");
  const password = join(root,"owner");
  const heartbeat = join(root,"poll");
  const owner = secret();
  const app = secret();
  const jwt = secret();
  const state = sites[site] = {site,parent,root,data,port,postgresExe,heartbeat,events:"",token:token(jwt,site),jwt,apiPort,started:false,pid:null,launchAttempted:false,launchChildCreated:null,launchOutcome:null,postmaster:null,parentIdentity:null,rootIdentity:null,dataIdentity:null};
  if (process.platform === "win32") {
    state.parentIdentity = pathIdentity(parent);
    state.rootIdentity = pathIdentity(root);
  }
  const ctl = action => {
    if (process.platform === "win32" && action === "start") return startWindowsCluster(site,state,tool("pg_ctl"),env);
    execFileSync(tool("pg_ctl"),["-D",data,"-w","-l",join(root,"postgres.log"),action],{env});
  };
  state.ctl = ctl;
  writeFileSync(password,owner+"\n",{mode:0o600,flag:"wx"});
  execFileSync(tool("initdb"),["-D",data,"-U","postgres","--auth=scram-sha-256",
    "--pwfile="+password,"--encoding=UTF8","--locale=C"],{env});
  rmSync(password);
  appendFileSync(join(data,"postgresql.conf"),`\nport=${port}\nlisten_addresses='${host}'\nunix_socket_directories=''\n`);
  if (process.platform === "win32") state.dataIdentity = pathIdentity(data);
  ctl("start");
  state.started = true;
  function query(input,user="postgres",database="taukei") {
    return execFileSync(tool("psql"),["-XqAtw","-v","ON_ERROR_STOP=1","-h",host,"-p",String(port),"-U",user,"-d",database],{
      input,encoding:"utf8",env:{...env,PGPASSWORD:user==="postgres"?owner:app}
    }).trim();
  }
  const verified = Date.now();
  assert.equal(realpathSync(query("SHOW data_directory","postgres","postgres")),realpathSync(data));
  query("CREATE DATABASE taukei","postgres","postgres");
  query(`\\i db/bootstrap/00-runtime-role.sql
    ALTER ROLE taukei_app PASSWORD '${app}';
    REVOKE TEMP ON DATABASE taukei FROM PUBLIC;
    REVOKE CREATE ON SCHEMA public FROM PUBLIC;
    \\i db/migrations/0001_sales_authority.sql
    \\i db/migrations/0002_idempotency_retirement.sql`);
  const target = query(`SELECT current_database(),current_user,inet_server_port(),rolsuper,rolcreatedb,rolcreaterole,
    has_table_privilege('payments','INSERT,UPDATE,DELETE') FROM pg_roles WHERE rolname=current_user`,"taukei_app");
  assert.equal(target,`taukei|taukei_app|${port}|f|f|f|f`);
  if (process.platform === "win32") console.log(site,"phase pre-seed database/role verification",target,`${Date.now() - verified}ms`);
  else console.log(site,"pre-seed target",target);
  query("\\i db/seeds/0001_synthetic.sql");
  query(`\\i db/migrations/0003_auth_boundaries.sql
    SELECT admin_bind_installation('${site}', 'merchant-synthetic', 'outlet-synthetic', '${host}:${apiPort}');`);
  state.query = query;
  state.processes = [];
  const launch = () => {
    rmSync(heartbeat,{force:true});
    state.processes = [];
    for (const entry of ["main","worker"]) {
      const child = spawn(process.execPath,[`apps/api/dist/${entry}.js`],{
        stdio:["ignore","pipe","inherit"],env:{...env,NODE_ENV:"development",
          PORT:String(apiPort),API_HOST:host,INSTALLATION_ID:site,BRAND_NAME:`Synthetic ${site}`,
          DATABASE_URL:`postgres://taukei_app:${app}@${host}:${port}/taukei`,
          WORKER_ID:`worker-${site}`,WORKER_HEARTBEAT:heartbeat,AUTH_JWT_SECRET:entry==="main"?jwt:"",API_ALLOWED_HOSTS:entry==="main"?`${host}:${apiPort}`:""}
      });
      child.tkEntry = entry;
      child.tkSite = site;
      child.tkExpectedExit = false;
      state.processes.push(child);
      children.push(child);
      child.stdout.on("data",chunk=>{
        if (entry==="worker") state.events = (state.events+chunk).slice(-65536);
      });
      const unexpectedFailure = error => {
        if (!child.tkExpectedExit && !stop.signal.aborted) {
          console.error(`Native app ${site}/${entry} stream or process error`,
            error?.message ?? String(error));
          stop.abort(error instanceof Error ? error : new Error(String(error)));
        }
      };
      child.once("exit",() => unexpectedFailure(new Error(`Native app ${site}/${entry} exited unexpectedly`)));
      child.once("error",unexpectedFailure);
      child.stdout.on("error",unexpectedFailure);
      child.stderr?.on("error",unexpectedFailure);
    }
  };
  launch();
  state.restart = async () => {
    const snapshot = list => list.map(child=>({role:child.tkEntry,pid:child.pid}));
    const postgresPid = () => Number(readFileSync(join(state.data,"postmaster.pid"),"utf8").split(/\r?\n/,1)[0]);
    const before = snapshot(state.processes);
    const windows = process.platform === "win32";
    const verifiedPostmaster = () => windows ? verifyRecordedPostmaster(state,env) : null;
    const beforePostgres = verifiedPostmaster();
    if (windows) assert.ok(beforePostgres,`${site} verified PostgreSQL ownership before restart`);
    const beforePostgresPid = postgresPid();
    const appShutdown = await stopAppChildren(state.processes.splice(0));
    if (appShutdown.unresolved.length) {
      state.processes.push(...appShutdown.unresolved.map(item=>item.child));
      const detail = appShutdown.unresolved.map(item=>`${item.role} pid ${item.pid}`).join(",");
      throw Error(`${site} app shutdown unresolved (${detail}); retaining fixture without PostgreSQL shutdown`);
    }
    if (windows) {
      await stopVerifiedWindowsCluster(state,tool("pg_ctl"),env,{requireRunning:true});
      verifyWindowsTempTree(state);
      state.postmaster = null;
      state.pid = null;
      state.launchAttempted = false;
      state.launchChildCreated = null;
      state.launchOutcome = null;
    } else {
      state.ctl("stop");
    }
    state.ctl("start");
    const afterPostgres = verifiedPostmaster();
    if (windows) assert.ok(afterPostgres,`${site} newly verified PostgreSQL ownership after restart`);
    const afterPostgresPid = afterPostgres ? afterPostgres.pid : postgresPid();
    assert.notEqual(afterPostgresPid,beforePostgresPid,`${site} PostgreSQL restarted on the same data directory`);
    if (windows) assert.notEqual(afterPostgres.creationMs,beforePostgres.creationMs,`${site} PostgreSQL process creation changed on restart`);
    launch();
    await ready(site);
    const info = {
      before,
      after: snapshot(state.processes),
      postgresBeforePid: beforePostgresPid,
      postgresAfterPid: afterPostgresPid,
      dataDirectory: realpathSync(state.data),
      restartedAt: new Date().toISOString()
    };
    console.log(site,"restarted API, worker and PostgreSQL on retained data",JSON.stringify(info));
    return info;
  };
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
  const appShutdownCheck = await appShutdownReleaseCheck();
  console.log("Native unresolved-app release check",JSON.stringify(appShutdownCheck));
  startSite("a",55431,3101);
  startSite("b",55432,3102);
  await Promise.all(["a","b"].map(ready));
  const sql = (site,input)=>sites[site].query(input);
  const tokens = {a:sites.a.token,b:sites.b.token};
  const readWorkerLogs = site=>{
    const log = sites[site].events;
    return log.slice(0,log.lastIndexOf("\n")+1);
  };
  await smoke(sql,tokens,{jwtKeys:{a:sites.a.jwt,b:sites.b.jwt},readWorkerLogs});
  await retryChecks(sql,tokens,{restartSite:site=>sites[site].restart(),readWorkerLogs});
  await authChecks(sql,tokens,{jwtKeys:{a:sites.a.jwt,b:sites.b.jwt}});
  await Promise.all(["a","b"].map(ready));
  if (stop.signal.aborted) {
    throw stop.signal.reason instanceof Error
      ? stop.signal.reason
      : new Error("Native child or stream failure aborted the run");
  }
  console.log("Native A/B passed including TK-005 retries, restarts, retirement, SQL reconciliation and auth boundaries");
  if (command==="up") {
    for (const state of Object.values(sites)) {
      writeFileSync(join(state.root,"cashier.token"),state.token,{flag:"wx",mode:0o600});
    }
    console.log("Keep this terminal open. Press Ctrl+C to stop and remove both disposable installations.");
    if (!stop.signal.aborted) await once(stop.signal,"abort");
    if (!interrupted) throw Error("Native child exited");
  }
} finally {
  let appShutdown;
  try {
    appShutdown = await stopAppChildren(children);
  } catch (error) {
    appShutdown = {
      results: [],
      confirmed: [],
      unresolved: children.map(child=>({
        child,pid:child.pid??null,site:child.tkSite??null,role:child.tkEntry??null,
        confirmed:false,reason:error.message
      }))
    };
  }
  const unresolvedUnknown = appShutdown.unresolved.some(item=>!item.site);
  const unresolvedSites = new Set(appShutdown.unresolved.map(item=>item.site).filter(Boolean));
  if (appShutdown.unresolved.length) {
    process.exitCode = 1;
    const unresolvedReleased = appShutdown.unresolved.map(({child,...item})=>({
      ...item,
      release:releaseUnresolvedAppChild(child)
    }));
    console.error("Native app shutdown unresolved; retaining affected fixtures",
      JSON.stringify(unresolvedReleased));
  }
  for (const state of Object.values(sites)) {
    if (unresolvedUnknown || unresolvedSites.has(state.site)) {
      process.exitCode = 1;
      console.error("Retained fixture after unresolved app shutdown",state.root);
      continue;
    }
    try {
      if (process.platform === "win32") {
        await cleanupWindowsState(state,tool("pg_ctl"),env);
      } else {
        if (state.started) state.ctl("stop");
        assert.ok(!existsSync(join(state.data,"postmaster.pid")));
        rmSync(state.root,{recursive:true,maxRetries:5});
        console.log("Removed",state.root);
      }
    } catch (error) {
      process.exitCode = 1;
      console.error("Inspect retained directory",state.root,error.message);
    }
  }
}
