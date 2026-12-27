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
import { token } from "./token.mjs";
import { installPopulatedCashReview,checkPreReviewCases } from "../tests/cash-upgrade.mjs";

const host = "127.0.0.1";
const secret = () => randomBytes(32).toString("hex");
const command = process.argv[2];
assert.ok(["doctor","smoke","up","restore"].includes(command),"Use doctor, smoke, restore or up");
assert.ok(Number(process.versions.node.split(".")[0]) >= 24);
assert.ok(process.env.TAUKEI_PG_BIN,"Set TAUKEI_PG_BIN to the PostgreSQL bin directory");
const bin = realpathSync(process.env.TAUKEI_PG_BIN);
const tool = name => join(bin,name+(process.platform==="win32"?".exe":""));
const env = Object.fromEntries(Object.entries(process.env).filter(([name])=>!/^PG|^TAUKEI_|^AUTH_/i.test(name)));
const installedStrict = process.argv.includes("--installed-strict");
if (installedStrict) assert.ok(command==="smoke" && process.argv.includes("--strict-cash") && process.argv.includes("--intents"),
  "--installed-strict requires smoke --intents --strict-cash");
if (installedStrict) {
  const previous = process.env.TAUKEI_PREVIOUS_DIST;
  assert.ok(previous && isAbsolute(previous), "Set TAUKEI_PREVIOUS_DIST to the absolute trusted pre-upgrade API dist directory");
  for (const entry of ["main.js", "worker.js"]) {
    assert.ok(statSync(join(previous, entry)).isFile());
  }
}
const restoreStrict = process.argv.includes("--restore-strict");
if (restoreStrict) assert.ok(command==="smoke" && process.argv.includes("--strict-cash") && process.argv.includes("--intents"));
const versions = new Set();
console.log("Node",process.version,"PostgreSQL tools",bin);
for (const name of ["postgres","initdb","pg_ctl","psql",...(command === "restore" || restoreStrict ? ["pg_dump"] : [])]) {
  const version = execFileSync(tool(name),["--version"],{env,encoding:"utf8"}).trim();
  console.log(version);
  versions.add(version.match(/PostgreSQL\) (\S+)/)?.[1]);
}
assert.equal(versions.size,1,"Mixed PostgreSQL versions");
assert.match([...versions][0],/^(17|18|19)(\.|beta|rc)/);
for (const port of [55431,55432,3101,3102,...(restoreStrict?[55433]:[])]) {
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

async function cleanupWindowsState(state,pgCtl,childEnv) {
  try {
    verifyWindowsTempTree(state);
    const pidFile = join(state.data,"postmaster.pid");
    if (existsSync(pidFile)) {
      if (!state.postmaster) throw Error(`postmaster.pid exists without recorded ownership: ${pidFile}`);
      const identity = verifyRecordedPostmaster(state,childEnv);
      console.log("cleanup verified live postmaster",`pid=${identity.pid}`,`creation=${identity.creationMs}`,`data=${identity.data}`,`port=${identity.port}`);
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
    } else {
      const matches = matchingPostmasters(state,childEnv);
      if (matches.length) throw Error(`postmaster pid ${matches.map(match => match.pid).join(",")} has no verified postmaster.pid`);
      assertRecordedPidNotRunning(state,childEnv,15_000," without verified postmaster.pid");
      const launchNeverStarted = state.launchOutcome === "spawn-error" && state.launchChildCreated === false;
      if (state.launchAttempted && state.launchOutcome !== "returned" && !launchNeverStarted) {
        throw Error(`launch outcome ${state.launchOutcome ?? "unknown"} without verified postmaster.pid`);
      }
      if (state.launchAttempted && state.launchOutcome === "returned" && !state.postmaster) {
        throw Error("launcher returned without verified postmaster");
      }
      if (!(await listenerGone(state.port))) throw Error(`port ${state.port} still busy`);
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
  const state = sites[site] = {site,sessionVersion:1,parent,root,data,port,postgresExe,heartbeat,events:"",token:token(jwt,site),jwt,apiPort,started:false,pid:null,launchAttempted:false,launchChildCreated:null,launchOutcome:null,postmaster:null,parentIdentity:null,rootIdentity:null,dataIdentity:null};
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
  if(command==="smoke" && process.argv.includes("--intents")){
    state.authorityRace=async(first,second,prepare)=>{
      const {authorityRace}=await import("../tests/authority-race.mjs");
      return authorityRace({host,port,user:"postgres",database:"taukei",password:owner},state,first,second,prepare);
    };
  }
  const verified = Date.now();
  assert.equal(realpathSync(query("SHOW data_directory","postgres","postgres")),realpathSync(data));
  query("CREATE DATABASE taukei","postgres","postgres");
  if (site === "recovery") {
    state.query = query;
    query("\\i db/bootstrap/00-runtime-role.sql");
    return;
  }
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
  query(`\\set site ${site}
    \\i db/migrations/0004_kitchen.sql
    \\i db/migrations/0005_cash.sql
    \\i db/migrations/0006_intents.sql`);
  state.query = query;
  if (command === "smoke" && process.argv.includes("--intents")) {
    state.preReviewCases = installPopulatedCashReview(state,installedStrict);
  } else query("\\i db/migrations/0008_cash_review.sql");
  query(`\\set site ${site}
    \\i db/seeds/0004_kitchen.sql`);
  if(!installedStrict) { query("\\i db/migrations/0009_readiness.sql"); rotateMembership(); }
  function rotateMembership(){
    query("\\i db/migrations/0011_membership.sql");
    query("\\i db/migrations/0013_authority.sql");
    query("\\i db/migrations/0014_lifecycle.sql");
    state.sessionVersion=2;
    state.token=token(jwt,site,undefined,2);
  }
  if ((command === "restore" || restoreStrict) && site === "a") {
    const args = ["-h",host,"-p",String(port),"-U","postgres","-w"];
    const options = {env:{...env,PGPASSWORD:owner}};
    state.dump = () => execFileSync(tool("pg_dump"),[...args,"-d","taukei"],{
      ...options, timeout:60000, maxBuffer:16*1024*1024
    });
    state.restore = () => spawn(tool("psql"),[...args,"-XqAt","-v","ON_ERROR_STOP=1","-d","restore_a"],{
      ...options, stdio:["pipe","pipe","inherit"], timeout:60000
    });
  }
  const launch = legacy => {
    const running=[];
    for (const entry of ["main","worker"]) {
      const child = spawn(process.execPath,[resolve(legacy ? process.env.TAUKEI_PREVIOUS_DIST : "apps/api/dist",entry+".js")],{
        stdio:["ignore","pipe","inherit"],env:{...env,NODE_ENV:"development",
          PORT:String(apiPort),API_HOST:host,INSTALLATION_ID:site,BRAND_NAME:`Synthetic ${site}`,
          DATABASE_URL:`postgres://taukei_app:${app}@${host}:${port}/taukei`,
          WORKER_ID:`worker-${site}`,WORKER_HEARTBEAT:heartbeat,AUTH_JWT_SECRET:entry==="main"?jwt:"",
          API_ALLOWED_HOSTS:`${host}:${apiPort}`}
      });
      children.push(child);
      child.stdout.on("data",chunk=>{
        if (entry==="worker") state.events = (state.events+chunk).slice(-65536);
      });
      running.push(child);
      child.once("exit",()=>{if(!child.killed)stop.abort()});
      child.once("error",()=>stop.abort());
    }
    return running;
  };
  const initial=launch(installedStrict);
  if(installedStrict) state.upgradeRuntime=async commit=>{
    await Promise.all(initial.map(async child=>{
      const closed=once(child,"close");
      child.kill();
      await closed;
    }));
    commit();
    query("\\i db/migrations/0009_readiness.sql");
    rotateMembership();
    launch(false);
    await ready(site);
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
  startSite("a",55431,3101);
  startSite("b",55432,3102);
  await Promise.all(["a","b"].map(ready));
  if (!installedStrict && command === "smoke") {
    const { readinessChecks } = await import("../tests/readiness.mjs");
    await readinessChecks(sites.a, sites.b.apiPort);
    await readinessChecks(sites.b, sites.a.apiPort);
  }
  await smoke((site,input)=>sites[site].query(input),{a:sites.a.token,b:sites.b.token},{
    sessionVersion:installedStrict?1:2,
    jwtKeys:{a:sites.a.jwt,b:sites.b.jwt},
    readWorkerLogs:site=>{
      const log = sites[site].events;
      return log.slice(0,log.lastIndexOf("\n")+1);
    }
  });
  if (command === "restore") {
    const { restoreDrill } = await import("./restore-drill.mjs");
    await restoreDrill(sites.a, sites.b);
  } else await authChecks((site,input)=>sites[site].query(input),{a:sites.a.token,b:sites.b.token},{
    sessionVersion:installedStrict?1:2,
    jwtKeys:{a:sites.a.jwt,b:sites.b.jwt},
  });
  await Promise.all(["a","b"].map(ready));
  if (command === "smoke" && process.argv.includes("--kitchen")) {
    const { kitchenChecks } = await import("../tests/kitchen/live.mjs");
    await kitchenChecks(sites);
  }
  // The installed path delays 0008 until after strict cutover.
  if (!installedStrict && command === "smoke" && process.argv.includes("--intents")) {
    for (const site of Object.values(sites)) {
      stop.signal.throwIfAborted();
      await checkPreReviewCases(site,"compatibility",stop.signal);
    }
  }
  if (process.argv.includes("--strict-cash") && ["up","smoke"].includes(command)) {
    const { cutover } = await import("../tests/cash-upgrade.mjs");
    for (const site of Object.values(sites)) {
      stop.signal.throwIfAborted();
      if (command === "smoke") await cutover(site,stop.signal,installedStrict);
      else site.query("\\i db/migrations/0007_strict_cash.sql");
      if (command === "smoke" && process.argv.includes("--intents")) {
        await checkPreReviewCases(site,"strict",stop.signal);
      }
      stop.signal.throwIfAborted();
    }
    console.log("Strict synthetic register enabled on A/B");
  }
  if (command === "smoke" && process.argv.includes("--intents")) {
    const { intentChecks } = await import("../tests/intents.mjs");
    await intentChecks(sites,stop.signal);
    if (installedStrict && process.argv.includes("--kitchen")) {
      const { kitchenReadiness } = await import("../tests/kitchen/live.mjs");
      for (const site of [sites.a, sites.b]) {
        // The earlier stream revocation rotated this specific staff member.
        const sessionVersion = Number(site.query("SELECT session_version FROM staff WHERE id='staff-kitchen-a'"));
        await kitchenReadiness({...site, sessionVersion});
      }
    }
    if (restoreStrict) {
      // Fence the disposable source before dumping, without starting target writers.
      const source = sites.a;
      source.query("ALTER ROLE taukei_app NOLOGIN; SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename='taukei_app'");
      startSite("recovery",55433,3101);
      const target = sites.recovery;
      const identity = "SELECT system_identifier FROM pg_control_system()";
      assert.notEqual(source.query(identity),target.query(identity));
      target.query("REVOKE TEMP ON DATABASE taukei FROM PUBLIC");
      target.query(source.dump());
      assert.equal(target.query("SELECT has_database_privilege('taukei_app',current_database(),'TEMP,CREATE')"),"f");
      target.query(readFileSync("tests/restored-cash.sql","utf8"));
      for (const table of ["intent_authority","cash_intents","no_cash_releases","cash_resolutions","retired_idempotency_keys","checkouts","orders","payments","payment_allocations","receipts","checkout_requests","outbox_events"]) {
        const sql = "SELECT count(*),md5(string_agg(row_to_json(t)::text,',' ORDER BY row_to_json(t)::text)) FROM "+table+" t";
        const expected = source.query(sql);
        assert.ok(Number(expected.split("|")[0])>0);
        assert.equal(target.query(sql),expected,table);
      }
      for (const sequence of ["order_number_seq","receipt_number_seq"]) {
        const sql = "SELECT last_value,is_called FROM "+sequence;
        assert.equal(target.query(sql),source.query(sql),sequence);
      }
      assert.equal(target.query("SELECT count(*) FROM no_cash_releases r JOIN checkouts c ON c.id=r.checkout_id"),"0");
      assert.equal(target.query("SELECT has_table_privilege('taukei_app','payments','INSERT')"),"f");
      console.log("Distinct cluster restore passed with twelve matching tables, both sequences and release isolation");
    }
  }
  if (command !== "restore") console.log("Native A/B passed including job isolation, post-commit loss, SQL reconciliation and auth/role boundaries");
  if (command==="up") {
    for (const state of Object.values(sites)) {
      writeFileSync(join(state.root,"kitchen.token"),token(state.jwt,state.site,"staff-kitchen-a",2),{flag:"wx",mode:0o600});
      writeFileSync(join(state.root,"cashier.token"),state.token,{flag:"wx",mode:0o600});
      writeFileSync(join(state.root,"manager.token"),token(state.jwt,state.site,"staff-manager-a",2),{flag:"wx",mode:0o600});
    }
    const closeProof = process.argv.includes("--mobile-proof")
      ? await (await import("../tests/mobile/response-loss.mjs")).serveResponseLoss(sites)
      : undefined;
    try {
      console.log("Keep this terminal open. Press Ctrl+C to stop and remove both disposable installations.");
      if (!stop.signal.aborted) await once(stop.signal,"abort");
      if (!interrupted) throw Error("Native child exited");
    } finally {
      await closeProof?.();
    }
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
