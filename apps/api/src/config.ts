import { randomUUID } from "node:crypto";

// Route registration and schema checks must agree for this process lifetime.
export const staffCatalogEnabled = process.env.TAUKEI_STAFF_CATALOG === "enabled";
export const syntheticIntegratedEnabled = process.env.TAUKEI_SYNTHETIC_INTEGRATED === "enabled";
export const strictCatalogEnabled = process.env.TAUKEI_STRICT_CATALOG === "enabled";
export const strictCatalogDrawerWitnessEnabled = process.env.TAUKEI_STRICT_CATALOG_DRAWER_WITNESS === "enabled";
export const strictCatalogDrawerCountEnabled = process.env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT === "enabled";
export const strictCatalogDrawerReadEnabled = process.env.TAUKEI_STRICT_CATALOG_DRAWER_READ === "enabled";
export const strictCatalogPostingEnabled = process.env.TAUKEI_STRICT_CATALOG_POSTING === "enabled";
export const strictCatalogSettlementEnabled = process.env.TAUKEI_STRICT_CATALOG_SETTLEMENT === "enabled";
export const strictCatalogPrepareEnabled = process.env.TAUKEI_STRICT_CATALOG_PREPARE === "enabled";
export const strictCatalogCashEnabled = process.env.TAUKEI_STRICT_CATALOG_CASH === "enabled";

export const practiceCashEnabled = staffCatalogEnabled &&
  process.env.NODE_ENV === "test" && process.env.TAUKEI_CASH_LAB === "synthetic";

export const practiceKitchenEnabled = practiceCashEnabled &&
  process.env.TAUKEI_PRACTICE_KITCHEN === "enabled";
export const openingEvidenceEnabled = practiceCashEnabled &&
  process.env.TAUKEI_OPENING_EVIDENCE === "enabled";

export interface AppConfig {
  nodeEnv: string;
  port: number;
  databaseUrl: string;
  authJwtSecret: string;
  authIssuer: string;
  authAudience: string;
  installationId: string;
  allowedHosts: readonly string[];
  authSessionTtlSeconds: number;
  authCookieSecure: boolean;
  brandName: string;
  workerId: string;
  workerPollMs: number;
  testClockIso: string | undefined;
}

function required(name: string, env: NodeJS.ProcessEnv = process.env): string {
  const value = env[name]?.trim();
  if (!value) {
    throw new Error(`Missing required environment variable ${name}`);
  }
  return value;
}

function parseInteger(name: string, fallback: number): number {
  const raw = process.env[name];
  if (!raw) return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 1) {
    throw new Error(`${name} must be a positive integer`);
  }
  return value;
}

export type NodeEnv = "development" | "test" | "production";

export function normalizedNodeEnv(env: NodeJS.ProcessEnv): NodeEnv {
  const value = env.NODE_ENV ?? "development";
  if (value !== "development" && value !== "test" && value !== "production") {
    throw new Error("Invalid NODE_ENV");
  }
  return value;
}

export function parseAllowedHosts(env: NodeJS.ProcessEnv = process.env): string[] {
  const hosts = required("API_ALLOWED_HOSTS", env)
    .split(",")
    .map((host) => host.trim().toLowerCase());
  const valid = hosts.length > 0 && hosts.every((host) => {
    const match = /^[a-z0-9][a-z0-9.-]*(?::([0-9]{1,5}))?$/.exec(host);
    if (!match) return false;
    if (match[1] === undefined) return true;
    const port = Number(match[1]);
    return port >= 1 && port <= 65535;
  });
  if (!valid) {
    throw new Error("API_ALLOWED_HOSTS must list explicit host[:port] values separated by commas");
  }
  return [...new Set(hosts)];
}

function parseBoolean(name: string, fallback: boolean): boolean {
  const raw = process.env[name]?.trim().toLowerCase();
  if (!raw) return fallback;
  if (raw !== "true" && raw !== "false") {
    throw new Error(`${name} must be true or false`);
  }
  return raw === "true";
}

export function loadConfig(worker = false): AppConfig {
  const authJwtSecret = worker ? "" : required("AUTH_JWT_SECRET");
  if (!worker && Buffer.byteLength(authJwtSecret, "utf8") < 32) {
    throw new Error("AUTH_JWT_SECRET must contain at least 32 bytes");
  }
  const nodeEnv = normalizedNodeEnv(process.env);
  const installationId = required("INSTALLATION_ID");
  if (!/^[a-z0-9][a-z0-9-]{0,31}$/.test(installationId)) {
    throw new Error("INSTALLATION_ID must match ^[a-z0-9][a-z0-9-]{0,31}$");
  }
  const sessionTtl = parseInteger("AUTH_SESSION_TTL_SECONDS", 28800);
  if (sessionTtl < 60 || sessionTtl > 86400) {
    throw new Error("AUTH_SESSION_TTL_SECONDS must be between 60 and 86400");
  }
  return {
    nodeEnv,
    port: parseInteger("PORT", 3001),
    databaseUrl: required("DATABASE_URL"),
    authJwtSecret,
    authIssuer: process.env.AUTH_ISSUER ?? "taukei-local-auth",
    authAudience: process.env.AUTH_AUDIENCE ?? "taukei-api",
    installationId,
    allowedHosts: parseAllowedHosts(),
    authSessionTtlSeconds: sessionTtl,
    authCookieSecure: parseBoolean("AUTH_COOKIE_SECURE", nodeEnv === "production"),
    brandName: process.env.BRAND_NAME ?? "Synthetic Restaurant",
    workerId: process.env.WORKER_ID ?? `worker-${randomUUID()}`,
    workerPollMs: parseInteger("WORKER_POLL_MS", 500),
    testClockIso: nodeEnv === "test" ? process.env.TAUKEI_TEST_CLOCK_ISO : undefined,
  };
}

export const APP_CONFIG = Symbol("APP_CONFIG");

export function validStationAddress(site: string, host: string): boolean {
  return /^[a-z][a-z0-9-]{2,31}$/.test(site) && !site.includes("synthetic") &&
      !host.includes("synthetic") &&
      host.length <= 253 && /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host);
}

// Enforce at bootstrap, including production workers that have no HTTP listener.
export function checkProduction(env: NodeJS.ProcessEnv, worker = false): void {
  if (env.TAUKEI_PRACTICE_KITCHEN !== undefined &&
      (env.TAUKEI_PRACTICE_KITCHEN !== "enabled" || env.NODE_ENV !== "test" ||
       env.TAUKEI_STAFF_CATALOG !== "enabled" || env.TAUKEI_CASH_LAB !== "synthetic" ||
       !env.TAUKEI_MTLS_PINS?.trim() || env.AUTH_COOKIE_SECURE?.trim().toLowerCase() !== "true" || worker ||
       ["TAUKEI_SYNTHETIC_INTEGRATED", "TAUKEI_OPENING_EVIDENCE", "TAUKEI_SYNTHETIC_SHIFT_CLOSE",
        "TAUKEI_STRICT_CATALOG", "TAUKEI_STRICT_CATALOG_CASH", "TAUKEI_STRICT_CATALOG_PREPARE",
        "TAUKEI_STRICT_CATALOG_SETTLEMENT", "TAUKEI_STRICT_CATALOG_POSTING", "TAUKEI_STRICT_CATALOG_DRAWER_READ",
        "TAUKEI_STRICT_CATALOG_DRAWER_COUNT", "TAUKEI_STRICT_CATALOG_DRAWER_WITNESS"].some(key => env[key] !== undefined)))
    throw Error("Practice kitchen requires a synthetic station API with device TLS and secure cookies");
  const nodeEnv = normalizedNodeEnv(env);
  if (env.TAUKEI_STRICT_CATALOG_DRAWER_WITNESS !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_DRAWER_WITNESS !== "enabled" || env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" ||
        env.TAUKEI_STRICT_CATALOG !== "enabled" || env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined ||
        env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined || env.TAUKEI_STRICT_CATALOG_POSTING !== undefined ||
        env.TAUKEI_STRICT_CATALOG_DRAWER_READ !== undefined || env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT !== undefined))
    throw Error("Strict drawer witness C03 requires exact A+B0 and a newly seeded private C02 fixture, without other profile flags");
  if (env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT !== "enabled" || env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" ||
        env.TAUKEI_STRICT_CATALOG !== "enabled" || env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined ||
        env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined || env.TAUKEI_STRICT_CATALOG_POSTING !== undefined ||
        env.TAUKEI_STRICT_CATALOG_DRAWER_READ !== undefined))
    throw Error("Strict drawer count C02 requires exact A+B0 and a fresh private C01 fixture, without other profile flags");
  if (env.TAUKEI_STRICT_CATALOG_DRAWER_READ !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_DRAWER_READ !== "enabled" || env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" ||
        env.TAUKEI_STRICT_CATALOG !== "enabled" || env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined ||
        env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined || env.TAUKEI_STRICT_CATALOG_POSTING !== undefined))
    throw Error("Strict drawer read C01 requires exact A+B0 and fresh private B2b fixture, without other profile flags");
  if (env.TAUKEI_STRICT_CATALOG_POSTING !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_POSTING !== "enabled" || env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" ||
        env.TAUKEI_STRICT_CATALOG !== "enabled" || env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined ||
        env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined))
    throw Error("Strict posting B2b requires the exact strict cash B0 sibling profile, without B1 or B2a");
  if (env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== "enabled" || env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" ||
        env.TAUKEI_STRICT_CATALOG !== "enabled" || env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined))
    throw Error("Strict settlement B2a requires the exact strict cash B0 sibling profile, without B1");
  if (env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_PREPARE !== "enabled" || env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" || env.TAUKEI_STRICT_CATALOG !== "enabled"))
    throw Error("Strict prepare B1 requires the exact strict cash B0 test profile");
  if (env.TAUKEI_STRICT_CATALOG_CASH !== undefined &&
      (env.TAUKEI_STRICT_CATALOG_CASH !== "enabled" || env.TAUKEI_STRICT_CATALOG !== "enabled"))
    throw Error("Strict cash B0 requires the exact strict catalog test profile");
  if (env.TAUKEI_STRICT_CATALOG !== undefined) {
    const pins = env.TAUKEI_MTLS_PINS?.split(",") ?? [];
    if (worker || env.TAUKEI_STRICT_CATALOG !== "enabled" || env.NODE_ENV !== "test" ||
        env.TAUKEI_SYNTHETIC_INTEGRATED !== "enabled" || env.TAUKEI_STAFF_CATALOG !== "enabled" ||
        env.TAUKEI_CASH_LAB !== "synthetic" || env.TAUKEI_OPENING_EVIDENCE !== "enabled" ||
        env.INSTALLATION_ID !== "bakaris-synthetic" || env.API_HOST !== "127.0.0.1" ||
        env.API_ALLOWED_HOSTS !== "pos.bakaris-synthetic.test" ||
        ["TAUKEI_STRICT","TAUKEI_DRAWER","TAUKEI_TABLE_LAB","TAUKEI_SYNTHETIC_SHIFT_CLOSE",
         "TAUKEI_OWNER_PRICES","TAUKEI_TEST_CLOCK_ISO"].some(key => env[key] !== undefined) ||
        pins.length !== 3 || new Set(pins).size !== 3 ||
        pins.some(pin => pin.length !== 95 || !/^(?:[A-F0-9]{2}:){31}[A-F0-9]{2}$/.test(pin)) ||
        !env.TAUKEI_MTLS_KEY?.trim() || !env.TAUKEI_MTLS_CERT?.trim() || !env.TAUKEI_MTLS_CA?.trim())
      throw Error("Invalid read-only strict catalog test profile");
  }
  if (env.TAUKEI_SYNTHETIC_INTEGRATED !== undefined && (
    env.TAUKEI_SYNTHETIC_INTEGRATED !== "enabled" || nodeEnv !== "test" ||
    env.TAUKEI_STAFF_CATALOG !== "enabled" || env.INSTALLATION_ID !== "bakaris-synthetic" ||
    env.API_HOST !== "127.0.0.1" ||
    parseAllowedHosts(env).join(",") !== "pos.bakaris-synthetic.test"
  )) throw Error("Invalid synthetic integrated site configuration");
  if (env.TAUKEI_SYNTHETIC_SHIFT_CLOSE !== undefined &&
    (env.TAUKEI_SYNTHETIC_SHIFT_CLOSE !== "enabled" || env.TAUKEI_SYNTHETIC_INTEGRATED !== "enabled" || nodeEnv !== "test"))
    throw Error("Synthetic shift close requires the integrated test profile");
  if (env.TAUKEI_OPENING_EVIDENCE !== undefined && (
    env.TAUKEI_OPENING_EVIDENCE !== "enabled" || nodeEnv !== "test" ||
    env.TAUKEI_STAFF_CATALOG !== "enabled" || env.TAUKEI_CASH_LAB !== "synthetic"
  )) throw Error("Opening evidence requires test mode, staff catalogue and practice cash");
  if (env.TAUKEI_CASH_LAB && nodeEnv !== "test")
    throw Error("Practice cash requires test mode");
  if (nodeEnv !== "production") return;
  if (env.TAUKEI_STAFF_CATALOG !== undefined && env.TAUKEI_STAFF_CATALOG !== "enabled")
    throw Error("Invalid production catalog selection");
  const site = env.INSTALLATION_ID ?? "";
  const allowedHosts = parseAllowedHosts(env);
  const host = allowedHosts.length === 1
    ? allowedHosts[0]
    : "";
  if (!validStationAddress(site,host) ||
      !env.BRAND_NAME?.trim() || /synthetic/i.test(env.BRAND_NAME) ||
      env.TAUKEI_TABLE_LAB || env.TAUKEI_DRAWER || env.TAUKEI_TEST_CLOCK_ISO)
    throw Error("Expected one enrolled production installation without rehearsal flags");
  if (worker) return;
  if (env.API_HOST !== undefined && env.API_HOST !== "127.0.0.1" ||
      !env.TAUKEI_MTLS_PINS?.trim() ||
      !env.AUTH_ISSUER?.trim() || env.AUTH_ISSUER === "taukei-local-auth" ||
      !env.AUTH_AUDIENCE?.trim() ||
      (env.AUTH_COOKIE_SECURE?.trim().toLowerCase() || "true") !== "true")
    throw Error("Production requires local binding, device TLS, issuer, audience and secure cookies");
}

// The isolated kitchen must not coexist with any typed/strict synthetic profile.
export function practiceKitchenActive(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.TAUKEI_PRACTICE_KITCHEN !== "enabled") return false;
  try { checkProduction(env); return true; } catch { return false; }
}

// Controllers recheck this at request time so a misregistered route still fails closed.
export function syntheticShiftCloseEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.TAUKEI_SYNTHETIC_SHIFT_CLOSE !== "enabled" ||
      env.TAUKEI_SYNTHETIC_INTEGRATED !== "enabled" ||
      env.TAUKEI_STAFF_CATALOG !== "enabled" ||
      env.NODE_ENV !== "test") return false;
  try {
    checkProduction(env);
    return true;
  } catch {
    return false;
  }
}

export function strictCatalogActive(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.TAUKEI_STRICT_CATALOG !== "enabled") return false;
  try {
    checkProduction(env);
    return true;
  } catch {
    return false;
  }
}

// B0 is an independent read-only expiry-carrier profile.
export function strictCatalogCashActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_CASH === "enabled" && strictCatalogActive(env);
}

export function strictCatalogPrepareActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_PREPARE === "enabled" && strictCatalogCashActive(env);
}

// B2a is a separate pre-settlement sibling; the flag is not cash authority.
export function strictCatalogSettlementActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_SETTLEMENT === "enabled" &&
    env.TAUKEI_STRICT_CATALOG_PREPARE === undefined && strictCatalogCashActive(env);
}

// B2b is a separate disposable synthetic posting sibling, never cash authority.
export function strictCatalogPostingActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_POSTING === "enabled" &&
    env.TAUKEI_STRICT_CATALOG_PREPARE === undefined && env.TAUKEI_STRICT_CATALOG_SETTLEMENT === undefined &&
    strictCatalogCashActive(env);
}

// C01 adds only a read-only whole-shift basis over the exact private B2b fixture.
export function strictCatalogDrawerReadActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_DRAWER_READ === "enabled" &&
    env.TAUKEI_STRICT_CATALOG_PREPARE === undefined && env.TAUKEI_STRICT_CATALOG_SETTLEMENT === undefined &&
    env.TAUKEI_STRICT_CATALOG_POSTING === undefined && strictCatalogCashActive(env);
}

// C02 adds a synthetic count hold, but never grants closure or cash authority.
export function strictCatalogDrawerCountActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT === "enabled" &&
    env.TAUKEI_STRICT_CATALOG_DRAWER_READ === undefined && env.TAUKEI_STRICT_CATALOG_PREPARE === undefined &&
    env.TAUKEI_STRICT_CATALOG_SETTLEMENT === undefined && env.TAUKEI_STRICT_CATALOG_POSTING === undefined && strictCatalogCashActive(env);
}

// C03 is a separate synthetic witness-only profile over one frozen count.
export function strictCatalogDrawerWitnessActive(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TAUKEI_STRICT_CATALOG_DRAWER_WITNESS === "enabled" &&
    env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT === undefined && env.TAUKEI_STRICT_CATALOG_DRAWER_READ === undefined &&
    env.TAUKEI_STRICT_CATALOG_PREPARE === undefined && env.TAUKEI_STRICT_CATALOG_SETTLEMENT === undefined &&
    env.TAUKEI_STRICT_CATALOG_POSTING === undefined && strictCatalogCashActive(env);
}

// Opening evidence authority is re-derived at request time; anything other
// than the exact tested profile fails closed.
export function openingEvidenceActive(env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.TAUKEI_OPENING_EVIDENCE !== "enabled" ||
      env.TAUKEI_STAFF_CATALOG !== "enabled" ||
      env.TAUKEI_CASH_LAB !== "synthetic" ||
      env.NODE_ENV !== "test") return false;
  try {
    checkProduction(env);
    return true;
  } catch {
    return false;
  }
}

// The public menu is a separate process with a guest hostname. It still may
// not silently inherit production mode or rehearsal switches.
export function checkGuestProduction(env: NodeJS.ProcessEnv, site: string, host: string): void {
  const nodeEnv = normalizedNodeEnv(env);
  if (env.TAUKEI_PRACTICE_KITCHEN !== undefined)
    throw Error("Practice kitchen mode is unavailable to guest processes");
  if (env.TAUKEI_STRICT_CATALOG !== undefined || env.TAUKEI_STRICT_CATALOG_CASH !== undefined || env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined || env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined || env.TAUKEI_STRICT_CATALOG_POSTING !== undefined || env.TAUKEI_STRICT_CATALOG_DRAWER_READ !== undefined || env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT !== undefined || env.TAUKEI_STRICT_CATALOG_DRAWER_WITNESS !== undefined)
    throw Error("Strict catalog mode is unavailable to guest processes");
  if (env.TAUKEI_SYNTHETIC_INTEGRATED !== undefined)
    throw Error("Synthetic integrated mode is unavailable to guest processes");
  if (env.TAUKEI_SYNTHETIC_SHIFT_CLOSE !== undefined)
    throw Error("Synthetic shift close is unavailable to guest processes");
  if (env.TAUKEI_OPENING_EVIDENCE !== undefined)
    throw Error("Opening evidence is unavailable to guest processes");
  if (env.TAUKEI_CASH_LAB && nodeEnv !== "test")
    throw Error("Practice cash requires test mode");
  if (nodeEnv !== "production") return;
  if (env.TAUKEI_STAFF_CATALOG !== undefined && env.TAUKEI_STAFF_CATALOG !== "enabled")
    throw Error("Invalid production catalog selection");
  const port = Number(env.GUEST_PORT?.trim());
  if (!validStationAddress(site,host) ||
      !env.BRAND_NAME?.trim() || /synthetic/i.test(env.BRAND_NAME) ||
      env.TAUKEI_TABLE_LAB || env.TAUKEI_DRAWER || env.TAUKEI_TEST_CLOCK_ISO ||
      !Number.isInteger(port) || port < 1 || port > 65535)
    throw Error("Expected one enrolled production guest origin without rehearsal flags");
}
