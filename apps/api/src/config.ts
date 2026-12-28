import { randomUUID } from "node:crypto";

// Route registration and schema checks must agree for this process lifetime.
export const staffCatalogEnabled = process.env.TAUKEI_STAFF_CATALOG === "enabled";

export const practiceCashEnabled = staffCatalogEnabled &&
  process.env.NODE_ENV === "test" && process.env.TAUKEI_CASH_LAB === "synthetic";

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

function required(name: string): string {
  const value = process.env[name]?.trim();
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

function parseAllowedHosts(): string[] {
  const hosts = required("API_ALLOWED_HOSTS")
    .split(",")
    .map((host) => host.trim().toLowerCase());
  if (hosts.length === 0 || hosts.some((host) => !/^[a-z0-9][a-z0-9.-]*(:[0-9]{1,5})?$/.test(host))) {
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
  const nodeEnv = process.env.NODE_ENV ?? "development";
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
      host.length <= 253 && /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host);
}

// Enforce at bootstrap, including production workers that have no HTTP listener.
export function checkProduction(env: NodeJS.ProcessEnv, worker = false): void {
  if (env.NODE_ENV !== undefined && !["development","test","production"].includes(env.NODE_ENV))
    throw Error("Invalid NODE_ENV");
  if (env.TAUKEI_CASH_LAB && env.NODE_ENV !== "test")
    throw Error("Practice cash requires test mode");
  if (env.NODE_ENV !== "production") return;
  if (env.TAUKEI_STAFF_CATALOG !== undefined && env.TAUKEI_STAFF_CATALOG !== "enabled")
    throw Error("Invalid production catalog selection");
  const site = env.INSTALLATION_ID ?? "";
  const host = env.API_ALLOWED_HOSTS ?? "";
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
