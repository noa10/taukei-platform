import { randomUUID } from "node:crypto";

export interface AppConfig {
  nodeEnv: string;
  port: number;
  databaseUrl: string;
  authJwtSecret: string;
  authIssuer: string;
  authAudience: string;
  installationId: string;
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

export function loadConfig(worker = false): AppConfig {
  const authJwtSecret = worker ? "" : required("AUTH_JWT_SECRET");
  if (!worker && Buffer.byteLength(authJwtSecret, "utf8") < 32) {
    throw new Error("AUTH_JWT_SECRET must contain at least 32 bytes");
  }
  return {
    nodeEnv: process.env.NODE_ENV ?? "development",
    port: parseInteger("PORT", 3001),
    databaseUrl: required("DATABASE_URL"),
    authJwtSecret,
    authIssuer: process.env.AUTH_ISSUER ?? "taukei-local-auth",
    authAudience: process.env.AUTH_AUDIENCE ?? "taukei-api",
    installationId: required("INSTALLATION_ID"),
    brandName: process.env.BRAND_NAME ?? "Synthetic Restaurant",
    workerId: process.env.WORKER_ID ?? `worker-${randomUUID()}`,
    workerPollMs: parseInteger("WORKER_POLL_MS", 500),
    testClockIso: process.env.NODE_ENV === "test" ? process.env.TAUKEI_TEST_CLOCK_ISO : undefined,
  };
}

export const APP_CONFIG = Symbol("APP_CONFIG");
