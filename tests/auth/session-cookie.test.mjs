import assert from "node:assert/strict";
import test from "node:test";
import { AuthService } from "../../apps/api/dist/auth.service.js";
import { loadConfig } from "../../apps/api/dist/config.js";

const baseConfig = {
  nodeEnv: "development",
  port: 3001,
  databaseUrl: "postgres://unused",
  authJwtSecret: "s".repeat(32),
  authIssuer: "taukei-local-auth",
  authAudience: "taukei-api",
  installationId: "a",
  allowedHosts: ["127.0.0.1:3101"],
  authSessionTtlSeconds: 28800,
  authCookieSecure: true,
  brandName: "Synthetic a",
  workerId: "worker-a",
  workerPollMs: 500,
  testClockIso: undefined,
};

test("secure session and clearing cookies carry Secure and HTTP-only flags", () => {
  const auth = new AuthService(baseConfig, null);
  assert.equal(
    auth.sessionCookie("synthetic-token"),
    "taukei_session_a=synthetic-token; HttpOnly; SameSite=Strict; Path=/api/v1; Max-Age=28800; Secure",
  );
  assert.equal(
    auth.clearSessionCookie(),
    "taukei_session_a=; HttpOnly; SameSite=Strict; Path=/api/v1; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure",
  );
  const development = new AuthService({ ...baseConfig, authCookieSecure: false }, null);
  assert.ok(!development.sessionCookie("synthetic-token").includes("Secure"));
  assert.ok(!development.clearSessionCookie().includes("Secure"));
});

test("AUTH_COOKIE_SECURE defaults from NODE_ENV and can be overridden", () => {
  const keys = [
    "NODE_ENV",
    "INSTALLATION_ID",
    "DATABASE_URL",
    "AUTH_JWT_SECRET",
    "API_ALLOWED_HOSTS",
    "AUTH_COOKIE_SECURE",
  ];
  const previous = Object.fromEntries(keys.map((key) => [key, process.env[key]]));
  try {
    Object.assign(process.env, {
      NODE_ENV: "production",
      INSTALLATION_ID: "a",
      DATABASE_URL: "postgres://unused",
      AUTH_JWT_SECRET: "s".repeat(32),
      API_ALLOWED_HOSTS: "127.0.0.1:3101",
    });
    delete process.env.AUTH_COOKIE_SECURE;
    assert.equal(loadConfig().authCookieSecure, true);
    process.env.NODE_ENV = "development";
    assert.equal(loadConfig().authCookieSecure, false);
    process.env.AUTH_COOKIE_SECURE = "true";
    assert.equal(loadConfig().authCookieSecure, true);
    process.env.AUTH_COOKIE_SECURE = "false";
    process.env.NODE_ENV = "production";
    assert.equal(loadConfig().authCookieSecure, false);
  } finally {
    for (const key of keys) {
      if (previous[key] === undefined) delete process.env[key];
      else process.env[key] = previous[key];
    }
  }
});
