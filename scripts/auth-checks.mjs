import assert from "node:assert/strict";
import { createHash, createHmac, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { request as httpRequest } from "node:http";
import { setTimeout as delay } from "node:timers/promises";
import { isDeepStrictEqual, parseEnv } from "node:util";

const SITES = ["a", "b"];
const PORTS = { a: 3101, b: 3102 };
const COUNT_TABLES = [
  "checkouts",
  "orders",
  "order_items",
  "payments",
  "payment_allocations",
  "receipts",
  "checkout_requests",
  "outbox_events",
  "web_sessions",
  "outlet_memberships",
  "staff",
  "shifts",
  "installations",
  "merchants",
  "outlets",
];
const DEFAULT_CSV_HEADER =
  "order_id,receipt_id,order_number,business_date,payment_method,total_sen,tendered_sen,change_sen,status,paid_at,cashier_id";

const lit = (value) => `'${String(value).replaceAll("'", "''")}'`;
const hostFor = (site) => `127.0.0.1:${PORTS[site]}`;
const apiBase = (site) => `http://127.0.0.1:${PORTS[site]}/api/v1`;
const parseJson = (text) => {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
};

export function makeSaleBody(checkoutId, shiftId) {
  return {
    checkoutId,
    shiftId,
    items: [{ productId: "nasi-lemak-ayam", quantity: 1, modifierIds: ["extra-ayam"] }],
    payment: { method: "cash", tenderedSen: 2000 },
  };
}

export async function authChecks(sql, tokens, { jwtKeys, sessionVersion=2, ttlSeconds = 28800 } = {}) {
  const evidence = {
    a: { cases: [], sqlAssertions: [] },
    b: { cases: [], sqlAssertions: [] },
  };
  const keyFor = (site) =>
    jwtKeys?.[site] ?? parseEnv(readFileSync(`.runtime/${site}.env`, "utf8")).JWT_KEY;
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const signToken = (site, payload, header = { alg: "HS256", typ: "JWT" }) => {
    const data = `${encode(header)}.${encode(payload)}`;
    return `${data}.${createHmac("sha256", keyFor(site)).update(data).digest("base64url")}`;
  };
  const tokenFor = (site, sub, { header, payload, omit = [] } = {}) => {
    const now = Math.floor(Date.now() / 1000);
    const claims = {
      sub,
      iss: "taukei-local-auth",
      aud: "taukei-api",
      sv: 1,
      iat: now,
      exp: now + 3600,
      inst: site,
      ...payload,
    };
    for (const key of omit) delete claims[key];
    return signToken(site, claims, header ?? { alg: "HS256", typ: "JWT" });
  };

  async function api(site, path, options = {}) {
    const headers = { ...(options.headers ?? {}) };
    if (options.bearer !== undefined) headers.authorization = `Bearer ${options.bearer}`;
    if (options.cookie !== undefined) headers.cookie = options.cookie;
    if (options.csrf !== undefined) headers["x-csrf-token"] = options.csrf;
    let body;
    if (options.body !== undefined) {
      headers["content-type"] ??= "application/json";
      body = typeof options.body === "string" ? options.body : JSON.stringify(options.body);
    }
    const response = await fetch(`${apiBase(site)}${path}`, {
      method: options.method ?? "GET",
      headers,
      body,
      redirect: "manual",
    });
    const text = await response.text();
    const setCookie =
      typeof response.headers.getSetCookie === "function"
        ? response.headers.getSetCookie()
        : response.headers.get("set-cookie")
          ? [response.headers.get("set-cookie")]
          : [];
    return { status: response.status, headers: response.headers, text, json: parseJson(text), setCookie };
  }

  function raw(site, path, options = {}) {
    return new Promise((resolve, reject) => {
      const headers = {};
      for (const [key, value] of Object.entries(options.headers ?? {})) {
        headers[key.toLowerCase()] = value;
      }
      if (!Object.hasOwn(headers, "host")) headers.host = hostFor(site);
      const payload =
        options.body === undefined
          ? undefined
          : typeof options.body === "string"
            ? options.body
            : JSON.stringify(options.body);
      const request = httpRequest(
        {
          host: "127.0.0.1",
          port: PORTS[site],
          path,
          method: options.method ?? "GET",
          headers,
          setHost: false,
        },
        (response) => {
          const chunks = [];
          response.on("data", (chunk) => chunks.push(chunk));
          response.on("end", () => {
            const text = Buffer.concat(chunks).toString("utf8");
            resolve({ status: response.statusCode, headers: response.headers, text, json: parseJson(text) });
          });
        },
      );
      request.on("error", reject);
      if (payload !== undefined) request.write(payload);
      request.end();
    });
  }

  function expect(res, status, code, label) {
    assert.equal(
      res.status,
      status,
      `${label}: expected HTTP ${status}, got ${res.status}: ${res.text.slice(0, 300)}`,
    );
    if (code !== undefined) {
      assert.equal(
        res.json?.code,
        code,
        `${label}: expected code ${code}, got ${res.text.slice(0, 300)}`,
      );
    }
    const site = label.split(" ")[0];
    if (evidence[site]) {
      evidence[site].cases.push({
        case: label.slice(site.length + 1),
        status: res.status,
        code: res.json?.code ?? null,
      });
    }
  }

  function expectSqlError(site, query, fragment, label) {
    let error;
    try {
      sql(site, query);
    } catch (thrown) {
      error = thrown;
    }
    assert.ok(error, `${label}: expected SQL failure ${fragment}`);
    const text = `${error?.stderr ?? ""} ${error?.message ?? ""}`;
    assert.ok(text.includes(fragment), `${label}: expected ${fragment}, got ${text.slice(0, 400)}`);
    if (evidence[site]) {
      evidence[site].sqlAssertions.push({
        case: label.startsWith(`${site} `) ? label.slice(site.length + 1) : label,
        rejectedWith: fragment,
      });
    }
  }

  function counts(site) {
    const expression = COUNT_TABLES.map((table) => `(SELECT count(*) FROM ${table})`).join(",");
    return sql(site, `SELECT ${expression}`);
  }

  function rowState(site) {
    const state = {};
    for (const table of COUNT_TABLES) {
      const raw = sql(
        site,
        `SELECT count(*)::text || '|' || md5(COALESCE(string_agg(row_to_json(t)::text, E'\\n' ORDER BY row_to_json(t)::text), '')) FROM "${table}" t`,
      );
      const separator = raw.indexOf("|");
      assert.ok(separator > 0, `${site} row-state output for ${table}`);
      state[table] = {
        count: Number(raw.slice(0, separator)),
        digest: raw.slice(separator + 1),
      };
    }
    return state;
  }

  async function waitPublished(site, orderId) {
    for (let attempt = 0; attempt < 40; attempt += 1) {
      const status = sql(
        site,
        `SELECT status FROM outbox_events WHERE order_id=${lit(orderId)}`,
      );
      if (status === "published") return;
      await delay(250);
    }
    assert.fail(`${site} outbox event for ${orderId} was not published`);
  }

  async function login(site, staffId, expectedRole) {
    const token = tokenFor(site, staffId);
    const res = await api(site, "/auth/session", { method: "POST", bearer: token });
    expect(res, 201, undefined, `${site} login ${staffId}`);
    assert.match(res.headers.get("cache-control") ?? "", /no-store/, "login no-store");
    assert.equal(res.setCookie.length, 1, `${site} login Set-Cookie count`);
    const setCookie = res.setCookie[0];
    const attributes = setCookie.split(";").map((part) => part.trim());
    const pair = attributes[0];
    const separator = pair.indexOf("=");
    assert.ok(separator > 0);
    const cookieName = pair.slice(0, separator);
    const rawToken = pair.slice(separator + 1);
    assert.equal(cookieName, `taukei_session_${site}`);
    assert.match(rawToken, /^[A-Za-z0-9_-]{43}$/);
    assert.ok(attributes.includes("HttpOnly"), `${site} HttpOnly`);
    assert.ok(attributes.includes("SameSite=Strict"), `${site} SameSite=Strict`);
    assert.ok(attributes.includes("Path=/api/v1"), `${site} Path=/api/v1`);
    assert.ok(attributes.includes(`Max-Age=${ttlSeconds}`), `${site} Max-Age`);
    assert.ok(!attributes.some((value) => value.startsWith("Domain=")), `${site} no Domain`);
    assert.ok(!attributes.includes("Secure"), `${site} development cookie is not Secure`);
    assert.equal(res.json.staffId, staffId);
    assert.equal(res.json.role, expectedRole);
    assert.equal(res.json.merchantId, "merchant-synthetic");
    assert.equal(res.json.outletId, "outlet-synthetic");
    assert.equal(res.json.installationId, site);
    assert.ok(!JSON.stringify(res.json).includes(rawToken), "raw session token is not in JSON");
    const tokenHash = createHash("sha256").update(rawToken, "utf8").digest("hex");
    const expectedCsrf = createHmac("sha256", keyFor(site))
      .update(`taukei-csrf-v1\0${rawToken}`, "utf8")
      .digest("base64url");
    assert.equal(res.json.csrfToken, expectedCsrf);
    assert.equal(
      sql(site, `SELECT token_hash FROM web_sessions WHERE token_hash=${lit(tokenHash)}`),
      tokenHash,
    );
    assert.equal(
      sql(site, `SELECT count(*) FROM web_sessions WHERE token_hash=${lit(rawToken)}`),
      "0",
    );
    return {
      token,
      rawToken,
      cookieName,
      cookie: `${cookieName}=${rawToken}`,
      csrf: res.json.csrfToken,
      tokenHash,
      setCookie,
      body: res.json,
    };
  }

  async function postSale(site, { bearer, cookie, csrf, body, key, headers = {} }) {
    return api(site, "/sales", {
      method: "POST",
      bearer,
      cookie,
      csrf,
      headers: { "Idempotency-Key": key, ...headers },
      body,
    });
  }

  const contexts = {};
  for (const site of SITES) {
    const other = site === "a" ? "b" : "a";
    const ready = await api(site, "/health/ready");
    expect(ready, 200, undefined, `${site} ready`);
    assert.equal(ready.json.installationId, site);

    sql(
      site,
      `
INSERT INTO merchants (id, name, active) VALUES
  ('merchant-auth-other', 'Auth Other Merchant', true)
ON CONFLICT (id) DO UPDATE SET name=EXCLUDED.name, active=true;
INSERT INTO outlets (id, merchant_id, name, active) VALUES
  ('outlet-auth-other', 'merchant-synthetic', 'Auth Other Outlet', true),
  ('outlet-auth-other-merchant', 'merchant-auth-other', 'Auth Other Merchant Outlet', true)
ON CONFLICT (id) DO UPDATE SET merchant_id=EXCLUDED.merchant_id, name=EXCLUDED.name, active=true;
INSERT INTO staff (id, display_name, role, active) VALUES
  ('auth-owner', 'Auth Owner', 'owner', true),
  ('auth-manager', 'Auth Manager', 'manager', true),
  ('auth-cashier', 'Auth Cashier', 'cashier', true),
  ('auth-cashier-2', 'Auth Cashier 2', 'cashier', true),
  ('auth-guest', 'Auth Guest', 'cashier', true),
  ('auth-inactive-membership', 'Auth Inactive Membership', 'cashier', true),
  ('auth-role-drift', 'Auth Role Drift', 'manager', true),
  ('auth-inactive-staff', 'Auth Inactive Staff', 'owner', false),
  ('auth-session-expire', 'Auth Session Expire', 'cashier', true),
  ('auth-session-logout', 'Auth Session Logout', 'cashier', true),
  ('auth-session-sv', 'Auth Session Sv', 'cashier', true),
  ('auth-session-membership', 'Auth Session Membership', 'cashier', true),
  ('auth-session-role', 'Auth Session Role', 'cashier', true),
  ('auth-session-reauth', 'Auth Session Reauth', 'cashier', true),
  ('auth-other-outlet-manager', 'Auth Other Outlet Manager', 'manager', true),
  ('auth-other-merchant-owner', 'Auth Other Merchant Owner', 'owner', true),
  ('auth-outlet-manager', 'Auth Outlet Manager', 'manager', true),
  ('auth-other-merchant-manager', 'Auth Other Merchant Manager', 'manager', true)
ON CONFLICT (id) DO UPDATE SET role=EXCLUDED.role, active=EXCLUDED.active, session_version=1;
INSERT INTO outlet_memberships (staff_id, outlet_id, role, active) VALUES
  ('auth-owner', 'outlet-synthetic', 'owner', true),
  ('auth-manager', 'outlet-synthetic', 'manager', true),
  ('auth-cashier', 'outlet-synthetic', 'cashier', true),
  ('auth-cashier-2', 'outlet-synthetic', 'cashier', true),
  ('auth-inactive-membership', 'outlet-synthetic', 'cashier', false),
  ('auth-role-drift', 'outlet-synthetic', 'cashier', true),
  ('auth-inactive-staff', 'outlet-synthetic', 'owner', true),
  ('auth-session-expire', 'outlet-synthetic', 'cashier', true),
  ('auth-session-logout', 'outlet-synthetic', 'cashier', true),
  ('auth-session-sv', 'outlet-synthetic', 'cashier', true),
  ('auth-session-membership', 'outlet-synthetic', 'cashier', true),
  ('auth-session-role', 'outlet-synthetic', 'cashier', true),
  ('auth-session-reauth', 'outlet-synthetic', 'cashier', true),
  ('auth-other-outlet-manager', 'outlet-auth-other', 'manager', true),
  ('auth-other-merchant-owner', 'outlet-auth-other-merchant', 'owner', true),
  ('auth-outlet-manager', 'outlet-auth-other', 'manager', true),
  ('auth-other-merchant-manager', 'outlet-auth-other-merchant', 'manager', true)
ON CONFLICT (staff_id, outlet_id) DO UPDATE SET role=EXCLUDED.role, active=EXCLUDED.active;
INSERT INTO shifts (id, staff_id, opened_at, closed_at, opening_float_sen, outlet_id) VALUES
  ('auth-shift-cashier', 'auth-cashier', now() - interval '1 hour', NULL, 20000, 'outlet-synthetic'),
  ('auth-shift-cashier2', 'auth-cashier-2', now() - interval '1 hour', NULL, 20000, 'outlet-synthetic'),
  ('auth-shift-manager', 'auth-manager', now() - interval '1 hour', NULL, 20000, 'outlet-synthetic'),
  ('auth-shift-closed', 'auth-cashier', now() - interval '2 hours', now() - interval '1 hour', 20000, 'outlet-synthetic'),
  ('auth-shift-future', 'auth-cashier', now() + interval '1 hour', NULL, 20000, 'outlet-synthetic'),
  ('auth-shift-other-outlet-owned', 'auth-cashier', now() - interval '1 hour', NULL, 20000, 'outlet-auth-other'),
  ('auth-shift-other-outlet', 'auth-outlet-manager', now() - interval '1 hour', NULL, 20000, 'outlet-auth-other'),
  ('auth-shift-other-merchant', 'auth-other-merchant-manager', now() - interval '1 hour', NULL, 20000, 'outlet-auth-other-merchant')
ON CONFLICT (id) DO UPDATE SET
  staff_id=EXCLUDED.staff_id, opened_at=EXCLUDED.opened_at, closed_at=EXCLUDED.closed_at,
  opening_float_sen=EXCLUDED.opening_float_sen, outlet_id=EXCLUDED.outlet_id;
SELECT admin_bind_installation('auth-other-outlet', 'merchant-synthetic', 'outlet-auth-other', '127.0.0.1:3198');
SELECT admin_bind_installation('auth-other-merchant', 'merchant-auth-other', 'outlet-auth-other-merchant', '127.0.0.1:3199');
`,
    );

    const otherCheckoutId = `auth-other-checkout-${site}-${randomUUID()}`;
    const otherKey = `auth-other-key-${site}-${randomUUID()}`;
    const otherOrderId = sql(
      site,
      `SELECT api_create_sale_scoped(
        'auth-other-outlet','127.0.0.1:3198','auth-outlet-manager',1,NULL,
        ${lit(otherCheckoutId)},'auth-shift-other-outlet',${lit(otherKey)},
        repeat('b',64),${lit(JSON.stringify(makeSaleBody(otherCheckoutId, "auth-shift-other-outlet").items))},
        'cash',2000,now()
      )->>'orderId'`,
    )
      .trim()
      .split(/\r?\n/)
      .pop()
      .trim();
    assert.match(otherOrderId, /^[0-9a-f-]{36}$/);

    const otherMerchantCheckoutId = `auth-other-merchant-checkout-${site}-${randomUUID()}`;
    const otherMerchantKey = `auth-other-merchant-key-${site}-${randomUUID()}`;
    const otherMerchantOrderId = sql(
      site,
      `SELECT api_create_sale_scoped(
        'auth-other-merchant','127.0.0.1:3199','auth-other-merchant-manager',1,NULL,
        ${lit(otherMerchantCheckoutId)},'auth-shift-other-merchant',${lit(otherMerchantKey)},
        repeat('c',64),${lit(JSON.stringify(makeSaleBody(otherMerchantCheckoutId, "auth-shift-other-merchant").items))},
        'cash',2000,now()
      )->>'orderId'`,
    )
      .trim()
      .split(/\r?\n/)
      .pop()
      .trim();
    assert.match(otherMerchantOrderId, /^[0-9a-f-]{36}$/);

    const bearerCheckoutId = randomUUID();
    const bearerKey = `auth-bearer-key-${site}-${randomUUID()}`;
    const bearerSaleRes = await postSale(site, {
      bearer: tokenFor(site, "auth-cashier"),
      key: bearerKey,
      body: makeSaleBody(bearerCheckoutId, "auth-shift-cashier"),
    });
    expect(bearerSaleRes, 201, undefined, `${site} bearer sale`);
    assert.equal(bearerSaleRes.json.totalSen, 1500);
    assert.equal(bearerSaleRes.json.changeSen, 500);
    const bearerSale = bearerSaleRes.json;

    const managerCheckoutId = randomUUID();
    const managerKey = `auth-manager-key-${site}-${randomUUID()}`;
    const managerSaleRes = await postSale(site, {
      bearer: tokenFor(site, "auth-manager"),
      key: managerKey,
      body: makeSaleBody(managerCheckoutId, "auth-shift-manager"),
    });
    expect(managerSaleRes, 201, undefined, `${site} manager sale`);
    const managerSale = managerSaleRes.json;

    const sessions = {
      cashier: await login(site, "auth-cashier", "cashier"),
      manager: await login(site, "auth-manager", "manager"),
      owner: await login(site, "auth-owner", "owner"),
      expire: await login(site, "auth-session-expire", "cashier"),
      logout: await login(site, "auth-session-logout", "cashier"),
      sv: await login(site, "auth-session-sv", "cashier"),
      membership: await login(site, "auth-session-membership", "cashier"),
      role: await login(site, "auth-session-role", "cashier"),
    };

    contexts[site] = {
      site,
      other,
      otherCheckoutId,
      otherOrderId,
      otherMerchantCheckoutId,
      otherMerchantOrderId,
      bearerCheckoutId,
      bearerKey,
      bearerSale,
      managerCheckoutId,
      managerKey,
      managerSale,
      sessions,
      baselineCounts: counts(site),
    };
  }

  const sessionResilience = {};
  for (const site of SITES) {
    const ctx = contexts[site];
    const other = contexts[ctx.other];
    const reauthBearer = tokenFor(site, "auth-session-reauth");
    const initial = await login(site, "auth-session-reauth", "cashier");
    sql(
      site,
      `UPDATE web_sessions SET created_at=now()-interval '2 hours', expires_at=now()-interval '1 hour' WHERE token_hash=${lit(initial.tokenHash)}`,
    );
    expect(
      await api(site, "/auth/session", { cookie: initial.cookie }),
      401,
      "SESSION_REVOKED",
      `${site} reauth fixture expired cookie rejected`,
    );
    const expiredLogin = await api(site, "/auth/session", {
      method: "POST",
      bearer: reauthBearer,
      cookie: initial.cookie,
    });
    expect(expiredLogin, 201, undefined, `${site} reauthenticate past expired cookie`);
    assert.equal(expiredLogin.setCookie.length, 1, `${site} reauth sets one replacement cookie`);
    const replacementPair = expiredLogin.setCookie[0].split(";")[0];
    const replacementSeparator = replacementPair.indexOf("=");
    const replacementName = replacementPair.slice(0, replacementSeparator);
    const replacementToken = replacementPair.slice(replacementSeparator + 1);
    assert.equal(replacementName, `taukei_session_${site}`);
    assert.match(replacementToken, /^[A-Za-z0-9_-]{43}$/);
    assert.notEqual(replacementToken, initial.rawToken, `${site} reauth replaces token`);
    expect(
      await api(site, "/auth/session", { cookie: replacementPair }),
      200,
      undefined,
      `${site} replacement session works`,
    );
    expect(
      await api(site, "/auth/session", { cookie: initial.cookie }),
      401,
      "SESSION_REVOKED",
      `${site} expired cookie stays rejected`,
    );

    const forgedCookie = `${initial.cookieName}=${"A".repeat(43)}`;
    const forgedLogin = await api(site, "/auth/session", {
      method: "POST",
      bearer: reauthBearer,
      cookie: forgedCookie,
    });
    expect(forgedLogin, 201, undefined, `${site} reauthenticate past forged cookie`);
    assert.notEqual(forgedLogin.text.includes("A".repeat(43)), true);

    const duplicateLogin = await api(site, "/auth/session", {
      method: "POST",
      bearer: reauthBearer,
      cookie: `${initial.cookie}; ${initial.cookie}`,
    });
    expect(duplicateLogin, 201, undefined, `${site} reauthenticate past duplicate cookies`);

    const crossSiteCookie = `${initial.cookieName}=${other.sessions.cashier.rawToken}`;
    const crossSiteLogin = await api(site, "/auth/session", {
      method: "POST",
      bearer: reauthBearer,
      cookie: crossSiteCookie,
    });
    expect(crossSiteLogin, 201, undefined, `${site} reauthenticate past foreign-installation cookie`);

    const validCookieLogin = await api(site, "/auth/session", {
      method: "POST",
      bearer: tokenFor(site, "auth-cashier"),
      cookie: ctx.sessions.cashier.cookie,
    });
    expect(validCookieLogin, 201, undefined, `${site} reauthenticate past valid cookie`);
    expect(
      await api(site, "/auth/session", { cookie: ctx.sessions.cashier.cookie }),
      200,
      undefined,
      `${site} existing session survives reauthentication`,
    );

    const emptyObjectLogin = await api(site, "/auth/session", {
      method: "POST",
      bearer: reauthBearer,
      body: {},
    });
    expect(emptyObjectLogin, 201, undefined, `${site} empty object login body allowed`);

    sessionResilience[site] = {
      expiredCookieRejected: true,
      expiredCookieReauthenticated: true,
      replacementCookieWorked: true,
      forgedCookieReauthenticated: true,
      duplicateCookieReauthenticated: true,
      foreignCookieReauthenticated: true,
      validCookieReauthenticated: true,
      existingSessionPreserved: true,
      emptyObjectBodyAccepted: true,
    };
  }

  const results = {};
  for (const site of SITES) {
    const ctx = contexts[site];
    const other = contexts[ctx.other];
    const session = ctx.sessions;
    const cashierBearer = tokenFor(site, "auth-cashier");
    const managerBearer = tokenFor(site, "auth-manager");
    const ownerBearer = tokenFor(site, "auth-owner");
    const negativeBefore = rowState(site);
    const probeCheckoutId = randomUUID();
    const probeKey = randomUUID();
    const probeBody = makeSaleBody(probeCheckoutId, "auth-shift-cashier");
    expect(
      await postSale(site, {
        bearer: tokenFor(site, "auth-guest"),
        key: probeKey,
        body: probeBody,
      }),
      403,
      "STAFF_FORBIDDEN",
      `${site} row probe guest bearer`,
    );
    expect(
      await postSale(site, {
        cookie: session.cashier.cookie,
        key: probeKey,
        body: probeBody,
      }),
      403,
      "CSRF_REQUIRED",
      `${site} row probe cookie missing csrf`,
    );
    expect(
      await postSale(site, {
        bearer: tokenFor(ctx.other, "auth-cashier"),
        key: probeKey,
        body: probeBody,
      }),
      401,
      "INVALID_SESSION",
      `${site} row probe cross-site bearer`,
    );
    expect(
      await postSale(site, {
        bearer: tokenFor(site, "auth-other-outlet-manager"),
        key: probeKey,
        body: probeBody,
      }),
      403,
      "STAFF_FORBIDDEN",
      `${site} row probe other-outlet bearer`,
    );

    const validSignature = tokenFor(site, "auth-cashier");
    const [validHeader, validPayload, validSignaturePart] = validSignature.split(".");
    const tamperedSignatureBytes = Buffer.from(validSignaturePart, "base64url");
    tamperedSignatureBytes[0] ^= 0x80;
    const wrongSignature = `${validHeader}.${validPayload}.${tamperedSignatureBytes.toString("base64url")}`;
    const now = Math.floor(Date.now() / 1000);
    const invalidTokens = [
      ["malformed", "not-a-token", "INVALID_SESSION"],
      ["alg", tokenFor(site, "auth-cashier", { header: { alg: "HS512", typ: "JWT" } }), "INVALID_SESSION"],
      ["typ", tokenFor(site, "auth-cashier", { header: { alg: "HS256", typ: "JWS" } }), "INVALID_SESSION"],
      ["headerExtra", tokenFor(site, "auth-cashier", { header: { alg: "HS256", typ: "JWT", kid: "1" } }), "INVALID_SESSION"],
      ["expired", tokenFor(site, "auth-cashier", { payload: { iat: now - 100, exp: now - 10 } }), "INVALID_SESSION"],
      ["futureIat", tokenFor(site, "auth-cashier", { payload: { iat: now + 120 } }), "INVALID_SESSION"],
      ["expTooLong", tokenFor(site, "auth-cashier", { payload: { exp: now + 31 * 24 * 3600 } }), "INVALID_SESSION"],
      ["lifetimeTooLong", tokenFor(site, "auth-cashier", { payload: { iat: now - 10 * 24 * 3600, exp: now + 20 * 24 * 3600 + 1 } }), "INVALID_SESSION"],
      ["issuer", tokenFor(site, "auth-cashier", { payload: { iss: "wrong-issuer" } }), "INVALID_SESSION"],
      ["audience", tokenFor(site, "auth-cashier", { payload: { aud: "wrong-audience" } }), "INVALID_SESSION"],
      ["missingInst", tokenFor(site, "auth-cashier", { omit: ["inst"] }), "INVALID_SESSION"],
      ["wrongInst", tokenFor(site, "auth-cashier", { payload: { inst: ctx.other } }), "INVALID_SESSION"],
      ["missingSv", tokenFor(site, "auth-cashier", { omit: ["sv"] }), "INVALID_SESSION"],
      ["svStale", tokenFor(site, "auth-cashier", { payload: { sv: 2 } }), "SESSION_REVOKED"],
      ["extraClaim", tokenFor(site, "auth-cashier", { payload: { role: "owner" } }), "INVALID_SESSION"],
      ["missingSub", tokenFor(site, "auth-cashier", { omit: ["sub"] }), "INVALID_SESSION"],
      ["wrongSignature", wrongSignature, "INVALID_SESSION"],
      ["crossSiteToken", tokenFor(ctx.other, "auth-cashier"), "INVALID_SESSION"],
    ];
    const invalidTokenResults = new Map();
    for (const [label, token, code] of invalidTokens) {
      const res = await api(site, `/checkouts/missing-${randomUUID()}`, { bearer: token });
      expect(res, 401, code, `${site} invalid token ${label}`);
      invalidTokenResults.set(label, res);
    }
    const lifetimeNow = Math.floor(Date.now() / 1000);
    const exactLifetimeToken = tokenFor(site, "auth-cashier", {
      payload: { iat: lifetimeNow - 10 * 24 * 3600, exp: lifetimeNow - 10 * 24 * 3600 + 30 * 24 * 3600 },
    });
    const exactLifetimeRes = await api(site, `/checkouts/missing-${randomUUID()}`, { bearer: exactLifetimeToken });
    expect(exactLifetimeRes, 404, "CHECKOUT_NOT_FOUND", `${site} token lifetime exactly 30 days accepted`);
    const lifetimeTooLongRes = invalidTokenResults.get("lifetimeTooLong");
    const jwtLifetimeProof = {
      overLimit: {
        lifetimeSeconds: 30 * 24 * 3600 + 1,
        remainingSecondsAtSigning: 20 * 24 * 3600 + 1,
        status: lifetimeTooLongRes.status,
        code: lifetimeTooLongRes.json?.code ?? null,
        rejected: true,
      },
      exactLimit: {
        lifetimeSeconds: 30 * 24 * 3600,
        remainingSecondsAtSigning: 20 * 24 * 3600,
        status: exactLifetimeRes.status,
        code: exactLifetimeRes.json?.code ?? null,
        accepted: true,
      },
    };
    expect(await api(site, `/checkouts/missing-${randomUUID()}`, { bearer: cashierBearer }), 404, "CHECKOUT_NOT_FOUND", `${site} valid bearer read miss`);
    expect(await api(site, `/checkouts/missing-${randomUUID()}`, { bearer: tokenFor(site, "staff-revoked-a") }), 401, "SESSION_REVOKED", `${site} inactive seed staff`);
    expect(await api(site, `/checkouts/missing-${randomUUID()}`, { bearer: tokenFor(site, "auth-inactive-staff") }), 401, "SESSION_REVOKED", `${site} inactive staff`);

    for (const [label, sub] of [
      ["guest", "auth-guest"],
      ["inactiveMembership", "auth-inactive-membership"],
      ["roleDrift", "auth-role-drift"],
      ["otherOutlet", "auth-other-outlet-manager"],
      ["otherMerchant", "auth-other-merchant-owner"],
    ]) {
      const token = tokenFor(site, sub);
      expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: token }), 403, "STAFF_FORBIDDEN", `${site} ${label} read`);
      expect(await api(site, "/reports/sales.csv", { bearer: token }), 403, "STAFF_FORBIDDEN", `${site} ${label} export`);
      expect(
        await postSale(site, {
          bearer: token,
          key: randomUUID(),
          body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
        }),
        403,
        "STAFF_FORBIDDEN",
        `${site} ${label} write`,
      );
    }

    const crossStoreBefore = { a: rowState("a"), b: rowState("b") };
    expect(await api(site, "/reports/sales.csv", { bearer: tokenFor(ctx.other, "auth-cashier") }), 401, "INVALID_SESSION", `${site} cross-site read`);
    expect(
      await api(site, `/checkouts/${other.bearerCheckoutId}`, {
        bearer: tokenFor(ctx.other, "auth-cashier"),
      }),
      401,
      "INVALID_SESSION",
      `${site} cross-site foreign checkout read`,
    );
    expect(
      await api(site, `/checkouts/${other.bearerCheckoutId}`, { bearer: cashierBearer }),
      404,
      "CHECKOUT_NOT_FOUND",
      `${site} foreign checkout hidden from local token`,
    );
    const localManagerForeignRead = await api(site, `/checkouts/${other.bearerCheckoutId}`, { bearer: managerBearer });
    expect(localManagerForeignRead, 404, "CHECKOUT_NOT_FOUND", `${site} foreign checkout hidden from local manager token`);
    const crossSiteManagerForeignRead = await api(site, `/checkouts/${other.bearerCheckoutId}`, {
      bearer: tokenFor(ctx.other, "auth-manager"),
    });
    expect(crossSiteManagerForeignRead, 401, "INVALID_SESSION", `${site} cross-site foreign checkout read as manager`);
    expect(
      await postSale(site, {
        bearer: tokenFor(ctx.other, "auth-cashier"),
        key: randomUUID(),
        body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
      }),
      401,
      "INVALID_SESSION",
      `${site} cross-site write`,
    );
    const crossStoreAfter = { a: rowState("a"), b: rowState("b") };
    assert.deepEqual(crossStoreAfter.a, crossStoreBefore.a, `${site} foreign read/write leaves A row values unchanged`);
    assert.deepEqual(crossStoreAfter.b, crossStoreBefore.b, `${site} foreign read/write leaves B row values unchanged`);
    const foreignStoreProof = {
      a: { before: crossStoreBefore.a, after: crossStoreAfter.a, unchanged: true },
      b: { before: crossStoreBefore.b, after: crossStoreAfter.b, unchanged: true },
    };
    const managerForeignProof = {
      targetSite: ctx.other,
      localManager: { status: localManagerForeignRead.status, code: localManagerForeignRead.json?.code ?? null },
      otherInstallationManager: {
        status: crossSiteManagerForeignRead.status,
        code: crossSiteManagerForeignRead.json?.code ?? null,
      },
      bothStoresUnchanged: true,
    };

    for (const [label, host, status, code] of [
      ["wrongHost", "evil.example", 421, "HOST_NOT_ALLOWED"],
      ["missingPort", "127.0.0.1", 421, "HOST_NOT_ALLOWED"],
      ["otherSiteHost", hostFor(ctx.other), 421, "HOST_NOT_ALLOWED"],
    ]) {
      const res = await raw(site, "/api/v1/health/ready", { headers: { host } });
      expect(res, status, code, `${site} ${label}`);
    }
    const hostOk = await raw(site, "/api/v1/health/ready", { headers: { host: hostFor(site) } });
    expect(hostOk, 200, undefined, `${site} raw allowed host`);
    const rawBadSale = await raw(site, "/api/v1/sales", {
      method: "POST",
      headers: {
        host: "evil.example",
        authorization: `Bearer ${cashierBearer}`,
        "idempotency-key": randomUUID(),
        "content-type": "application/json",
      },
      body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
    });
    expect(rawBadSale, 421, "HOST_NOT_ALLOWED", `${site} raw bad host sale`);

    const overrideHeaders = {
      "x-merchant-id": "merchant-auth-other",
      "x-outlet-id": "outlet-auth-other",
      "x-role": "owner",
      "x-staff-role": "owner",
      "x-staff-id": "auth-owner",
      "x-installation-id": ctx.other,
      "x-forwarded-host": "evil.example",
      forwarded: "for=evil.example",
    };
    for (const [header, value] of Object.entries(overrideHeaders)) {
      expect(
        await api(site, "/health/ready", { headers: { [header]: value } }),
        400,
        "BOUNDARY_OVERRIDE_REJECTED",
        `${site} header override ${header}`,
      );
    }
    for (const query of [
      "merchantId=merchant-auth-other",
      "outletId=outlet-auth-other",
      "role=owner",
      "staffId=auth-owner",
      "installationId=b",
      "merchant_id=x",
      "outlet_id=x",
      "staff_id=x",
      "installation_id=x",
    ]) {
      expect(
        await api(site, `/reports/sales.csv?${query}`, { bearer: managerBearer }),
        400,
        "BOUNDARY_OVERRIDE_REJECTED",
        `${site} query override ${query}`,
      );
    }
    for (const extra of ["merchantId", "outletId", "role", "staffId", "staffRole", "installationId"]) {
      expect(
        await postSale(site, {
          bearer: cashierBearer,
          key: randomUUID(),
          body: { ...makeSaleBody(randomUUID(), "auth-shift-cashier"), [extra]: "override" },
        }),
        400,
        "VALIDATION_ERROR",
        `${site} body override ${extra}`,
      );
    }
    for (const method of ["GET", "POST"]) {
      const path = method === "GET" ? `/checkouts/${ctx.bearerCheckoutId}` : "/sales";
      const res = await api(site, `${path}?outletId=outlet-auth-other`, {
        method,
        bearer: cashierBearer,
        headers: method === "POST" ? { "Idempotency-Key": randomUUID() } : undefined,
        body: method === "POST" ? makeSaleBody(randomUUID(), "auth-shift-cashier") : undefined,
      });
      expect(res, 400, "BOUNDARY_OVERRIDE_REJECTED", `${site} ${method} query override`);
    }
    expect(
      await postSale(site, {
        bearer: cashierBearer,
        key: randomUUID(),
        headers: { "x-role": "owner" },
        body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
      }),
      400,
      "BOUNDARY_OVERRIDE_REJECTED",
      `${site} sale header override`,
    );
    const cookieBadHost = await raw(site, "/api/v1/sales", {
      method: "POST",
      headers: {
        host: "evil.example",
        cookie: session.cashier.cookie,
        "x-csrf-token": session.cashier.csrf,
        "idempotency-key": randomUUID(),
        "content-type": "application/json",
      },
      body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
    });
    expect(cookieBadHost, 421, "HOST_NOT_ALLOWED", `${site} cookie bad host sale`);

    for (const [label, shiftId, bearer, code] of [
      ["otherOutletShift", "auth-shift-other-outlet", cashierBearer, "SHIFT_UNAVAILABLE"],
      ["otherOutletOwnedShift", "auth-shift-other-outlet-owned", cashierBearer, "SHIFT_UNAVAILABLE"],
      ["closedShift", "auth-shift-closed", cashierBearer, "SHIFT_UNAVAILABLE"],
      ["futureShift", "auth-shift-future", cashierBearer, "SHIFT_UNAVAILABLE"],
      ["otherCashierShift", "auth-shift-cashier2", cashierBearer, "SHIFT_UNAVAILABLE"],
      ["cashierOnOtherCashier", "auth-shift-cashier", tokenFor(site, "auth-cashier-2"), "SHIFT_UNAVAILABLE"],
    ]) {
      expect(
        await postSale(site, {
          bearer,
          key: randomUUID(),
          body: makeSaleBody(randomUUID(), shiftId),
        }),
        422,
        code,
        `${site} ${label}`,
      );
    }

    expect(await api(site, "/auth/session", { cookie: session.cashier.cookie }), 200, undefined, `${site} GET session`);
    const getSession = await api(site, "/auth/session", { cookie: session.cashier.cookie });
    assert.match(getSession.headers.get("cache-control") ?? "", /no-store/);
    assert.equal(getSession.json.staffId, "auth-cashier");
    assert.equal(getSession.json.csrfToken, session.cashier.csrf);
    expect(await api(site, "/auth/session", { bearer: cashierBearer }), 400, "AMBIGUOUS_AUTHENTICATION", `${site} GET session bearer only`);
    expect(await api(site, "/auth/session", { cookie: session.cashier.cookie, bearer: cashierBearer }), 400, "AMBIGUOUS_AUTHENTICATION", `${site} GET session both`);
    expect(await api(site, "/auth/session", { method: "POST", cookie: session.cashier.cookie }), 401, "UNAUTHENTICATED", `${site} login cookie only`);
    expect(await api(site, "/auth/session", { method: "POST", bearer: "bad" }), 401, "INVALID_SESSION", `${site} login invalid bearer`);
    expect(
      await api(site, "/auth/session", { method: "POST", bearer: "bad", cookie: session.cashier.cookie }),
      401,
      "INVALID_SESSION",
      `${site} login invalid bearer ignores cookie`,
    );
    const sessionRowsBeforeBadBodies = sql(site, "SELECT count(*) FROM web_sessions");
    const badSessionBodies = [
      ["staffOverride", { staffId: "auth-owner" }],
      ["roleOverride", { role: "owner" }],
      ["singleUnexpectedKey", { anything: null }],
      ["emptyKey", { "": 1 }],
      ["arrayBody", []],
      ["objectArrayBody", [{ role: "owner" }]],
      ["nestedBody", { session: { role: "owner" } }],
      ["textBody", "unexpected", { "content-type": "text/plain" }],
    ];
    for (const [label, body, headers] of badSessionBodies) {
      const rejected = await api(site, "/auth/session", {
        method: "POST",
        bearer: tokenFor(site, "auth-session-reauth"),
        headers,
        body,
      });
      expect(rejected, 400, "INVALID_SESSION_REQUEST", `${site} session body rejected ${label}`);
    }
    assert.equal(
      sql(site, "SELECT count(*) FROM web_sessions"),
      sessionRowsBeforeBadBodies,
      `${site} rejected session bodies create no session rows`,
    );
    const bodyRejectProof = {
      cases: badSessionBodies.map(([label]) => label),
      sessionRowsBefore: Number(sessionRowsBeforeBadBodies),
      sessionRowsAfter: Number(sql(site, "SELECT count(*) FROM web_sessions")),
      unchanged: true,
    };

    for (const [label, csrf, code] of [
      ["missingCsrf", undefined, "CSRF_REQUIRED"],
      ["wrongCsrf", "wrong-token", "CSRF_INVALID"],
    ]) {
      expect(
        await postSale(site, {
          cookie: session.cashier.cookie,
          csrf,
          key: randomUUID(),
          body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
        }),
        403,
        code,
        `${site} cookie sale ${label}`,
      );
      expect(
        await api(site, "/auth/session", { method: "DELETE", cookie: session.cashier.cookie, csrf }),
        403,
        code,
        `${site} cookie logout ${label}`,
      );
    }
    expect(await api(site, "/auth/session", { cookie: session.cashier.cookie }), 200, undefined, `${site} session survives rejected logout`);

    const forged = `${session.cashier.rawToken.slice(0, -1)}${session.cashier.rawToken.endsWith("A") ? "B" : "A"}`;
    expect(await api(site, "/auth/session", { cookie: `${session.cashier.cookieName}=${forged}` }), 401, "SESSION_REVOKED", `${site} forged cookie`);
    expect(await api(site, "/auth/session", { cookie: `${session.cashier.cookieName}=${cashierBearer}` }), 401, "SESSION_REVOKED", `${site} JWT as cookie`);
    expect(await api(site, "/auth/session", { cookie: `other=1; ${session.cashier.cookie}` }), 200, undefined, `${site} unrelated cookie allowed`);
    expect(await api(site, "/auth/session", { cookie: `${session.cashier.cookie}; ${session.cashier.cookie}` }), 400, "AMBIGUOUS_AUTHENTICATION", `${site} duplicate cookie`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: session.cashier.rawToken }), 401, "INVALID_SESSION", `${site} raw cookie as bearer`);
    expect(await api(site, "/auth/session", { cookie: `${session.cashier.cookieName}=${other.sessions.cashier.rawToken}` }), 401, "SESSION_REVOKED", `${site} other site token same cookie`);
    expect(await api(site, "/auth/session", { cookie: `${other.sessions.cashier.cookieName}=${other.sessions.cashier.rawToken}` }), 401, "UNAUTHENTICATED", `${site} other site cookie name`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { cookie: session.cashier.cookie, bearer: cashierBearer }), 400, "AMBIGUOUS_AUTHENTICATION", `${site} read both auth`);
    expect(
      await postSale(site, {
        cookie: session.cashier.cookie,
        csrf: session.cashier.csrf,
        bearer: cashierBearer,
        key: randomUUID(),
        body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
      }),
      400,
      "AMBIGUOUS_AUTHENTICATION",
      `${site} write both auth`,
    );
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { cookie: session.manager.cookie }), 200, undefined, `${site} manager cookie read`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: cashierBearer }), 200, undefined, `${site} cashier own read`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: tokenFor(site, "auth-cashier-2") }), 404, "CHECKOUT_NOT_FOUND", `${site} other cashier read`);
    expect(await api(site, `/checkouts/${ctx.otherCheckoutId}`, { bearer: managerBearer }), 404, "CHECKOUT_NOT_FOUND", `${site} manager other outlet read`);
    expect(await api(site, `/checkouts/${ctx.otherCheckoutId}`, { bearer: ownerBearer }), 404, "CHECKOUT_NOT_FOUND", `${site} owner other outlet read`);
    expect(await api(site, `/checkouts/${ctx.otherMerchantCheckoutId}`, { bearer: ownerBearer }), 404, "CHECKOUT_NOT_FOUND", `${site} owner other merchant read`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: cashierBearer }), 200, undefined, `${site} own read`);

    expect(await api(site, "/reports/sales.csv", { bearer: cashierBearer }), 403, "ROLE_FORBIDDEN", `${site} cashier bearer export`);
    expect(await api(site, "/reports/sales.csv", { cookie: session.cashier.cookie }), 403, "ROLE_FORBIDDEN", `${site} cashier cookie export`);
    for (const [label, bearer] of [
      ["guest", tokenFor(site, "auth-guest")],
      ["inactive membership", tokenFor(site, "auth-inactive-membership")],
      ["role drift", tokenFor(site, "auth-role-drift")],
      ["other outlet", tokenFor(site, "auth-other-outlet-manager")],
      ["other merchant", tokenFor(site, "auth-other-merchant-owner")],
    ]) {
      expect(await api(site, "/reports/sales.csv", { bearer }), 403, "STAFF_FORBIDDEN", `${site} export ${label}`);
    }
    expect(await api(site, "/reports/sales.csv", { bearer: tokenFor(site, "auth-inactive-staff") }), 401, "SESSION_REVOKED", `${site} inactive export`);
    expect(await api(site, "/reports/sales.csv", { bearer: managerBearer }), 200, undefined, `${site} manager export`);

    const tableChecks = [
      ["staff", "SELECT", "f"],
      ["shifts", "SELECT", "f"],
      ["web_sessions", "SELECT", "f"],
      ["installations", "SELECT", "f"],
      ["outlet_memberships", "SELECT", "f"],
      ["merchants", "SELECT", "f"],
      ["outlets", "SELECT", "f"],
      ["payments", "INSERT,UPDATE,DELETE", "f"],
      ["menu_items", "SELECT", "t"],
    ];
    for (const [table, privilege, expected] of tableChecks) {
      assert.equal(
        sql(site, `SELECT has_table_privilege('taukei_app',${lit(table)},${lit(privilege)})`),
        expected,
        `${site} table grant ${table} ${privilege}`,
      );
    }
    const functionChecks = [
      ["api_create_sale(text,text,text,text,text,jsonb,text,integer,timestamptz)", "f"],
      ["api_get_checkout(text,text)", "f"],
      ["taukei_auth_context(text,text,text,integer,text,timestamptz)", "f"],
      ["admin_bind_installation(text,text,text,text)", "f"],
      ["api_authorize_bearer(text,text,text,integer,timestamptz)", "t"],
      ["api_create_sale_scoped(text,text,text,integer,text,text,text,text,text,jsonb,text,integer,timestamptz)", "t"],
      ["api_get_checkout_scoped(text,text,text,text,integer,text,timestamptz)", "t"],
      ["api_export_sales(text,text,text,integer,text,timestamptz)", "t"],
    ];
    for (const [signature, expected] of functionChecks) {
      assert.equal(
        sql(site, `SELECT has_function_privilege('taukei_app',${lit(signature)},'EXECUTE')`),
        expected,
        `${site} function grant ${signature}`,
      );
    }
    const directSale = makeSaleBody(randomUUID(), "auth-shift-cashier");
    const directArgs = `'${site}','${hostFor(site)}','auth-cashier',1,NULL,${lit(directSale.checkoutId)},'auth-shift-cashier',${lit(randomUUID())},repeat('a',64),${lit(JSON.stringify(directSale.items))},'cash',2000,now()`;
    expectSqlError(
      site,
      `SET ROLE taukei_app; SELECT api_create_sale_scoped('${site}','evil-host','auth-cashier',1,NULL,${lit(directSale.checkoutId)},'auth-shift-cashier',${lit(randomUUID())},repeat('a',64),${lit(JSON.stringify(directSale.items))},'cash',2000,now());`,
      "HOST_NOT_ALLOWED",
      `${site} DB host guard`,
    );
    expectSqlError(
      site,
      `SET ROLE taukei_app; SELECT api_authorize_bearer('missing-installation', '${hostFor(site)}', 'auth-cashier', 1, now());`,
      "INSTALLATION_UNAVAILABLE",
      `${site} DB installation guard`,
    );
    expectSqlError(
      site,
      `SET ROLE taukei_app; SELECT api_create_sale_scoped('${site}','${hostFor(site)}','auth-guest',1,NULL,${lit(directSale.checkoutId)},'auth-shift-cashier',${lit(randomUUID())},repeat('a',64),${lit(JSON.stringify(directSale.items))},'cash',2000,now());`,
      "STAFF_FORBIDDEN",
      `${site} DB membership guard`,
    );
    expectSqlError(
      site,
      `SET ROLE taukei_app; SELECT api_export_sales('${site}','${hostFor(site)}','auth-cashier',1,NULL,now());`,
      "ROLE_FORBIDDEN",
      `${site} DB role guard`,
    );
    expectSqlError(
      site,
      `SET ROLE taukei_app; SELECT api_create_sale(${lit(directSale.checkoutId)},'auth-shift-cashier','auth-cashier',${lit(randomUUID())},repeat('a',64),${lit(JSON.stringify(directSale.items))},'cash',2000,now());`,
      "permission denied for function api_create_sale",
      `${site} old sale function revoked`,
    );
    expectSqlError(
      site,
      `SET ROLE taukei_app; SELECT * FROM web_sessions;`,
      "permission denied for table web_sessions",
      `${site} session table revoked`,
    );

    const originalBearerBody = makeSaleBody(ctx.bearerCheckoutId, "auth-shift-cashier");
    const storedRequest = JSON.parse(
      sql(
        site,
        `SELECT jsonb_build_object(
          'key', idempotency_key,
          'fingerprint', payload_fingerprint,
          'checkoutId', checkout_id,
          'staffId', staff_id,
          'outletId', outlet_id
        )::text FROM checkout_requests WHERE idempotency_key=${lit(ctx.bearerKey)}`,
      ),
    );
    assert.deepEqual(
      storedRequest,
      {
        key: ctx.bearerKey,
        fingerprint: storedRequest.fingerprint,
        checkoutId: ctx.bearerCheckoutId,
        staffId: "auth-cashier",
        outletId: "outlet-synthetic",
      },
      `${site} stored request binds staff, checkout and outlet`,
    );
    assert.match(storedRequest.fingerprint, /^[0-9a-f]{64}$/);
    const storedFingerprint = storedRequest.fingerprint;
    const storedItems = JSON.stringify(originalBearerBody.items);

    const authorizedReplay = await postSale(site, {
      bearer: tokenFor(site, "auth-cashier"),
      key: ctx.bearerKey,
      body: originalBearerBody,
    });
    expect(authorizedReplay, 201, undefined, `${site} authorized exact replay`);
    assert.ok(
      isDeepStrictEqual(authorizedReplay.json, ctx.bearerSale),
      `${site} authorized exact replay returns the original receipt`,
    );
    expect(
      await postSale(site, {
        bearer: tokenFor(site, "auth-cashier"),
        key: ctx.bearerKey,
        body: { ...originalBearerBody, payment: { method: "cash", tenderedSen: 2500 } },
      }),
      409,
      "IDEMPOTENCY_CONFLICT",
      `${site} replay changed tender`,
    );
    for (const [label, staffId, body] of [
      ["wrong staff", "auth-cashier-2", originalBearerBody],
      ["manager staff", "auth-manager", originalBearerBody],
      ["wrong checkout", "auth-cashier", makeSaleBody(ctx.managerCheckoutId, "auth-shift-cashier")],
      ["wrong shift", "auth-cashier", makeSaleBody(ctx.bearerCheckoutId, "auth-shift-closed")],
    ]) {
      expect(
        await postSale(site, {
          bearer: tokenFor(site, staffId),
          key: ctx.bearerKey,
          body,
        }),
        409,
        "IDEMPOTENCY_CONFLICT",
        `${site} replay binding rejects ${label}`,
      );
    }

    const unauthorizedPaidTargets = [];
    for (const [label, staffId, shiftId] of [
      ["other cashier", "auth-cashier-2", "auth-shift-cashier2"],
      ["same outlet manager", "auth-manager", "auth-shift-manager"],
    ]) {
      const key = `auth-paid-probe-${site}-${randomUUID()}`;
      expect(
        await postSale(site, {
          bearer: tokenFor(site, staffId),
          key,
          body: makeSaleBody(ctx.bearerCheckoutId, shiftId),
        }),
        404,
        "CHECKOUT_NOT_FOUND",
        `${site} paid target hidden from ${label}`,
      );
      unauthorizedPaidTargets.push(label);
    }
    expect(
      await postSale(site, {
        bearer: tokenFor(site, "auth-cashier"),
        key: `auth-paid-own-${site}-${randomUUID()}`,
        body: originalBearerBody,
      }),
      409,
      "CHECKOUT_ALREADY_PAID",
      `${site} authorized owner sees paid state`,
    );

    const replaySqlAttempts = [];
    for (const [label, args] of [
      [
        "wrong staff",
        `${lit(site)},${lit(hostFor(site))},'auth-cashier-2',1,NULL,${lit(ctx.bearerCheckoutId)},'auth-shift-cashier'`,
      ],
      [
        "wrong checkout",
        `${lit(site)},${lit(hostFor(site))},'auth-cashier',1,NULL,${lit(ctx.managerCheckoutId)},'auth-shift-cashier'`,
      ],
      [
        "wrong outlet",
        `'auth-other-outlet','127.0.0.1:3198','auth-outlet-manager',1,NULL,${lit(ctx.bearerCheckoutId)},'auth-shift-other-outlet'`,
      ],
      [
        "wrong shift",
        `${lit(site)},${lit(hostFor(site))},'auth-cashier',1,NULL,${lit(ctx.bearerCheckoutId)},'auth-shift-closed'`,
      ],
    ]) {
      expectSqlError(
        site,
        `SET ROLE taukei_app; SELECT api_create_sale_scoped(
          ${args},${lit(ctx.bearerKey)},${lit(storedFingerprint)},${lit(storedItems)},'cash',2000,now()
        );`,
        "IDEMPOTENCY_CONFLICT",
        `${site} DB replay binding rejects ${label}`,
      );
      replaySqlAttempts.push(label);
    }
    const directPaidTargetAttempts = [];
    for (const [label, args] of [
      [
        "other cashier",
        `${lit(site)},${lit(hostFor(site))},'auth-cashier-2',1,NULL,${lit(ctx.bearerCheckoutId)},'auth-shift-cashier2'`,
      ],
      [
        "other outlet manager",
        `'auth-other-outlet','127.0.0.1:3198','auth-outlet-manager',1,NULL,${lit(ctx.bearerCheckoutId)},'auth-shift-other-outlet'`,
      ],
      [
        "other merchant manager",
        `'auth-other-merchant','127.0.0.1:3199','auth-other-merchant-manager',1,NULL,${lit(ctx.bearerCheckoutId)},'auth-shift-other-merchant'`,
      ],
    ]) {
      expectSqlError(
        site,
        `SET ROLE taukei_app; SELECT api_create_sale_scoped(
          ${args},${lit(`auth-paid-sql-${site}-${randomUUID()}`)},repeat('e',64),${lit(storedItems)},'cash',2000,now()
        );`,
        "CHECKOUT_NOT_FOUND",
        `${site} DB paid target hidden from ${label}`,
      );
      directPaidTargetAttempts.push(label);
    }
    for (const [label, assignment] of [
      ["outlet", "outlet_id='outlet-auth-other'"],
      ["merchant", "merchant_id='merchant-auth-other'"],
      ["staff", "staff_id='auth-cashier-2'"],
      ["checkout", `checkout_id=${lit(ctx.managerCheckoutId)}`],
      ["fingerprint", "payload_fingerprint=repeat('d',64)"],
    ]) {
      expectSqlError(
        site,
        `UPDATE checkout_requests SET ${assignment} WHERE idempotency_key=${lit(ctx.bearerKey)};`,
        "IDEMPOTENCY_CONFLICT",
        `${site} immutable request ${label}`,
      );
    }
    const replayScopeProof = {
      storedRequest,
      authorizedReplayStatus: authorizedReplay.status,
      authorizedReplayMatchedOriginal: true,
      unauthorizedPaidTargets,
      dbPaidTargetsHidden: directPaidTargetAttempts,
      ownerPaidStatusVisible: true,
      dbReplayAttemptsRejected: replaySqlAttempts,
      immutableColumnsRejected: ["outlet", "merchant", "staff", "checkout", "fingerprint"],
    };
    expect(
      await api(site, "/health/ready"),
      200,
      undefined,
      `${site} health after negative checks`,
    );

    const negativeAfter = rowState(site);
    assert.deepEqual(
      negativeAfter,
      negativeBefore,
      `${site} rejected requests left every table row value and count unchanged`,
    );
    const probeRows = JSON.parse(
      sql(
        site,
        `SELECT jsonb_build_object(
          'checkout', (SELECT count(*) FROM checkouts WHERE id=${lit(probeCheckoutId)}),
          'order', (SELECT count(*) FROM orders WHERE checkout_id=${lit(probeCheckoutId)}),
          'payment', (SELECT count(*) FROM payments WHERE checkout_id=${lit(probeCheckoutId)}),
          'request', (SELECT count(*) FROM checkout_requests WHERE idempotency_key=${lit(probeKey)}),
          'outbox', (SELECT count(*) FROM outbox_events WHERE payload->>'checkoutId'=${lit(probeCheckoutId)})
        )`,
      ),
    );
    assert.deepEqual(
      probeRows,
      { checkout: 0, order: 0, payment: 0, request: 0, outbox: 0 },
      `${site} probe checkout and key have zero rows`,
    );

    const cookieSaleBody = makeSaleBody(randomUUID(), "auth-shift-cashier");
    const cookieSale = await postSale(site, {
      cookie: session.cashier.cookie,
      csrf: session.cashier.csrf,
      key: randomUUID(),
      body: cookieSaleBody,
    });
    expect(cookieSale, 201, undefined, `${site} cookie sale`);
    assert.equal(cookieSale.json.totalSen, 1500);
    assert.equal(cookieSale.json.changeSen, 500);
    await waitPublished(site, cookieSale.json.orderId);
    assert.equal(
      sql(
        site,
        `SELECT count(*) FROM orders o JOIN checkouts c ON c.id=o.checkout_id
          JOIN payments p ON p.sale_id=o.sale_id AND p.checkout_id=c.id
          JOIN receipts r ON r.order_id=o.id AND r.payment_id=p.id
          WHERE o.id=${lit(cookieSale.json.orderId)} AND c.id=${lit(cookieSaleBody.checkoutId)}
            AND o.total_sen=1500 AND p.total_sen=1500 AND r.total_sen=1500
            AND p.tendered_sen=2000 AND p.change_sen=500`,
      ),
      "1",
      `${site} cookie sale rows`,
    );
    const positiveControl = JSON.parse(
      sql(
        site,
        `SELECT jsonb_build_object(
          'checkoutId', c.id,
          'orderId', o.id,
          'receiptId', r.id,
          'paymentId', p.id,
          'orderTotalSen', o.total_sen,
          'orderStatus', o.status,
          'businessDate', o.business_date::text,
          'paymentTotalSen', p.total_sen,
          'tenderedSen', p.tendered_sen,
          'changeSen', p.change_sen,
          'paymentStatus', p.status,
          'receiptTotalSen', r.total_sen,
          'checkoutStatus', c.status,
          'outboxStatus', e.status,
          'outboxRevision', e.revision,
          'orderItemCount', (SELECT count(*) FROM order_items oi WHERE oi.order_id=o.id),
          'allocationTotalSen', (SELECT COALESCE(sum(amount_sen),0) FROM payment_allocations pa WHERE pa.payment_id=p.id)
        )
        FROM orders o
        JOIN checkouts c ON c.id=o.checkout_id AND c.order_id=o.id
        JOIN payments p ON p.sale_id=o.sale_id AND p.checkout_id=c.id
        JOIN receipts r ON r.order_id=o.id AND r.payment_id=p.id
        JOIN outbox_events e ON e.order_id=o.id AND e.topic='order.updated' AND e.revision=o.revision
        WHERE o.id=${lit(cookieSale.json.orderId)}`,
      ),
    );
    assert.deepEqual(
      {
        orderTotalSen: positiveControl.orderTotalSen,
        paymentTotalSen: positiveControl.paymentTotalSen,
        tenderedSen: positiveControl.tenderedSen,
        changeSen: positiveControl.changeSen,
        paymentStatus: positiveControl.paymentStatus,
        receiptTotalSen: positiveControl.receiptTotalSen,
        checkoutStatus: positiveControl.checkoutStatus,
        outboxStatus: positiveControl.outboxStatus,
        orderItemCount: positiveControl.orderItemCount,
        allocationTotalSen: positiveControl.allocationTotalSen,
      },
      {
        orderTotalSen: 1500,
        paymentTotalSen: 1500,
        tenderedSen: 2000,
        changeSen: 500,
        paymentStatus: "settled",
        receiptTotalSen: 1500,
        checkoutStatus: "paid",
        outboxStatus: "published",
        orderItemCount: 1,
        allocationTotalSen: 1500,
      },
      `${site} positive control row values`,
    );

    const expiredHash = session.expire.tokenHash;
    sql(
      site,
      `UPDATE web_sessions SET created_at=now()-interval '2 hours', expires_at=now()-interval '1 hour' WHERE token_hash=${lit(expiredHash)}`,
    );
    expect(await api(site, "/auth/session", { cookie: session.expire.cookie }), 401, "SESSION_REVOKED", `${site} expired session`);
    sql(site, `UPDATE staff SET session_version=session_version+1 WHERE id='auth-session-sv'`);
    expect(await api(site, "/auth/session", { cookie: session.sv.cookie }), 401, "SESSION_REVOKED", `${site} sv stale cookie`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: session.sv.token }), 401, "SESSION_REVOKED", `${site} sv stale bearer`);
    sql(site, `UPDATE outlet_memberships SET active=false WHERE staff_id='auth-session-membership' AND outlet_id='outlet-synthetic'`);
    expect(await api(site, "/auth/session", { cookie: session.membership.cookie }), ...(sessionVersion===1 ? [403,"STAFF_FORBIDDEN"] : [401,"SESSION_REVOKED"]), `${site} membership revoked cookie`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: session.membership.token }), ...(sessionVersion===1 ? [403,"STAFF_FORBIDDEN"] : [401,"SESSION_REVOKED"]), `${site} membership revoked bearer`);
    sql(site, `UPDATE staff SET role='manager' WHERE id='auth-session-role'`);
    expect(await api(site, "/auth/session", { cookie: session.role.cookie }), ...(sessionVersion===1 ? [403,"STAFF_FORBIDDEN"] : [401,"SESSION_REVOKED"]), `${site} role drift cookie`);
    expect(await api(site, `/checkouts/${ctx.bearerCheckoutId}`, { bearer: session.role.token }), ...(sessionVersion===1 ? [403,"STAFF_FORBIDDEN"] : [401,"SESSION_REVOKED"]), `${site} role drift bearer`);

    const logoutRowsBefore = sql(
      site,
      "SELECT count(*)::text || '|' || md5(COALESCE(string_agg(row_to_json(w)::text, E'\\n' ORDER BY row_to_json(w)::text), '')) FROM web_sessions w",
    );
    const badLogoutBodies = [
      ["roleOverride", { role: "owner" }],
      ["staffOverride", { staffId: "auth-owner" }],
      ["arrayBody", []],
      ["objectArrayBody", [{ role: "owner" }]],
      ["textBody", "unexpected", { "content-type": "text/plain" }],
    ];
    for (const [label, body, headers] of badLogoutBodies) {
      expect(
        await api(site, "/auth/session", {
          method: "DELETE",
          cookie: session.logout.cookie,
          csrf: session.logout.csrf,
          headers,
          body,
        }),
        400,
        "INVALID_SESSION_REQUEST",
        `${site} logout body rejected ${label}`,
      );
    }
    const logoutRowsAfter = sql(
      site,
      "SELECT count(*)::text || '|' || md5(COALESCE(string_agg(row_to_json(w)::text, E'\\n' ORDER BY row_to_json(w)::text), '')) FROM web_sessions w",
    );
    assert.equal(logoutRowsAfter, logoutRowsBefore, `${site} rejected logout bodies leave sessions unchanged`);
    expect(
      await api(site, "/auth/session", { cookie: session.logout.cookie }),
      200,
      undefined,
      `${site} session survives rejected logout bodies`,
    );
    const deleteBodyRejectProof = {
      cases: badLogoutBodies.map(([label]) => label),
      sessionRowsDigestBefore: logoutRowsBefore,
      sessionRowsDigestAfter: logoutRowsAfter,
      unchanged: true,
      sessionSurvived: true,
    };

    const logout = await api(site, "/auth/session", {
      method: "DELETE",
      cookie: session.logout.cookie,
      csrf: session.logout.csrf,
    });
    expect(logout, 204, undefined, `${site} logout`);
    assert.equal(logout.setCookie.length, 1);
    const clearCookie = logout.setCookie[0];
    assert.match(clearCookie, /^taukei_session_[ab]=;/);
    assert.match(clearCookie, /Max-Age=0/);
    assert.match(clearCookie, /Expires=Thu, 01 Jan 1970 00:00:00 GMT/);
    assert.ok(clearCookie.includes("HttpOnly"));
    assert.ok(clearCookie.includes("SameSite=Strict"));
    expect(await api(site, "/auth/session", { cookie: session.logout.cookie }), 401, "SESSION_REVOKED", `${site} logged out replay`);
    assert.equal(
      sql(site, `SELECT count(*) FROM web_sessions WHERE token_hash=${lit(session.logout.tokenHash)} AND revoked_at IS NOT NULL`),
      "1",
      `${site} logout stored revocation`,
    );

    // Freeze the database sale clock only. Authentication still uses real sessions.
    const midnightSale = (checkout, key, instant) => JSON.parse(sql(site,
      `SELECT api_create_sale_scoped(
        '${site}','${hostFor(site)}','auth-cashier',1,NULL,
        ${lit(checkout)},'auth-shift-cashier',${lit(key)},repeat('c',64),
        ${lit(JSON.stringify(makeSaleBody(checkout, "auth-shift-cashier").items))},
        'cash',2000,${lit(instant)}::timestamptz)`));
    const beforeCheckout = randomUUID();
    const beforeKey = randomUUID();
    const before = midnightSale(beforeCheckout, beforeKey, "2099-12-31T15:59:59.999Z");
    const after = midnightSale(randomUUID(), randomUUID(), "2099-12-31T16:00:00Z");
    assert.deepEqual(midnightSale(beforeCheckout, beforeKey, "2099-12-31T16:00:01Z"), before);
    assert.notEqual(before.orderId, after.orderId);
    for (const [day, sale] of [["2099-12-31", before], ["2100-01-01", after]]) {
      assert.equal(sale.businessDate, day);
      const ledger = sql(site, `SELECT o.business_date, r.id, r.total_sen, p.total_sen,
          p.tendered_sen, p.change_sen
        FROM orders o JOIN payments p ON p.sale_id=o.sale_id
        JOIN receipts r ON r.order_id=o.id AND r.payment_id=p.id
        WHERE o.id=${lit(sale.orderId)} AND p.status='settled'`);
      assert.equal(ledger, [day, sale.receiptId, 1500, 1500, 2000, 500].join("|"));
      const summary = await api(site, `/reports/sales?businessDate=${day}`, { bearer: managerBearer });
      expect(summary, 200, undefined, "daily manager report");
      assert.deepEqual(summary.json, {
        businessDate: day, saleCount: 1, totalSen: sale.totalSen,
        tenderedSen: sale.tenderedSen, changeSen: sale.changeSen,
      });
      const csv = await api(site, `/reports/sales.csv?businessDate=${day}`, { bearer: managerBearer });
      expect(csv, 200, undefined, "daily CSV");
      const lines = csv.text.trimEnd().split(/\r?\n/);
      assert.equal(lines.length, 2);
      assert.equal(lines[0], DEFAULT_CSV_HEADER);
      assert.deepEqual(lines[1].split(",").slice(0, 9), [
        sale.orderId, sale.receiptId, sale.orderNumber, day, "cash", "1500", "2000", "500", "settled",
      ]);
    }
    expect(await api(site, "/reports/sales?businessDate=2100-01-01", { bearer: cashierBearer }),
      403, "ROLE_FORBIDDEN", "cashier daily report");
    for (const path of ["sales", "sales.csv"]) {
      expect(await api(site, `/reports/${path}?businessDate=2100-02-29`, { bearer: managerBearer }),
        400, "INVALID_BUSINESS_DATE", "invalid calendar date");
    }
    console.log(site, "TK-007 midnight replay, receipt, ledger, daily report and CSV passed");

    const managerExport = await api(site, "/reports/sales.csv", { bearer: managerBearer });
    expect(managerExport, 200, undefined, `${site} manager CSV export`);
    assert.equal(managerExport.headers.get("content-type"), "text/csv; charset=utf-8");
    assert.match(
      managerExport.headers.get("content-disposition") ?? "",
      new RegExp(`^attachment; filename="sales-${site}-\\d{4}-\\d{2}-\\d{2}\\.csv"$`),
    );
    assert.match(managerExport.headers.get("cache-control") ?? "", /no-store/);
    assert.equal(managerExport.headers.get("pragma"), "no-cache");
    const csvLines = managerExport.text.trimEnd().split(/\r?\n/);
    assert.equal(csvLines[0], DEFAULT_CSV_HEADER);
    assert.ok(csvLines.length >= 4);
    for (const line of csvLines.slice(1)) assert.equal(line.split(",").length, 11);
    for (const orderId of [ctx.bearerSale.orderId, ctx.managerSale.orderId, cookieSale.json.orderId]) {
      assert.ok(managerExport.text.includes(orderId), `${site} export includes own order ${orderId}`);
    }
    for (const orderId of [ctx.otherOrderId, ctx.otherMerchantOrderId, other.bearerSale.orderId, other.managerSale.orderId]) {
      assert.ok(!managerExport.text.includes(orderId), `${site} export excludes foreign order ${orderId}`);
    }
    const managerCookieExport = await api(site, "/reports/sales.csv", { cookie: session.manager.cookie });
    expect(managerCookieExport, 200, undefined, `${site} manager cookie export`);
    assert.ok(managerCookieExport.text.includes(cookieSale.json.orderId));
    const ownerExport = await api(site, "/reports/sales.csv", { bearer: ownerBearer });
    expect(ownerExport, 200, undefined, `${site} owner CSV export`);
    assert.ok(ownerExport.text.includes(cookieSale.json.orderId));
    assert.ok(!ownerExport.text.includes(ctx.otherOrderId));
    assert.ok(!ownerExport.text.includes(ctx.otherMerchantOrderId));

    expectSqlError(
      site,
      "UPDATE shifts SET outlet_id='outlet-auth-other' WHERE id='auth-shift-cashier'",
      "SHIFT_UNAVAILABLE",
      `${site} immutable shift outlet`,
    );
    expectSqlError(
      site,
      "UPDATE shifts SET staff_id='auth-cashier-2' WHERE id='auth-shift-cashier'",
      "SHIFT_UNAVAILABLE",
      `${site} immutable shift staff`,
    );
    let historicalScopeProof;
    sql(site, "ALTER TABLE shifts DISABLE TRIGGER shifts_scope_guard");
    try {
      sql(site, "UPDATE shifts SET outlet_id='outlet-auth-other' WHERE id='auth-shift-cashier'");
      assert.equal(
        sql(site, "SELECT outlet_id FROM shifts WHERE id='auth-shift-cashier'"),
        "outlet-auth-other",
        `${site} historical scope fixture shift moved`,
      );
      const persistedScope = sql(
        site,
        `SELECT c.outlet_id || '|' || c.merchant_id || '|' || o.outlet_id || '|' || o.merchant_id || '|' || cr.outlet_id || '|' || cr.merchant_id
         FROM checkouts c
         JOIN orders o ON o.checkout_id = c.id
         JOIN checkout_requests cr ON cr.checkout_id = c.id
         WHERE c.id = ${lit(ctx.bearerCheckoutId)} AND cr.idempotency_key = ${lit(ctx.bearerKey)}`,
      );
      assert.equal(
        persistedScope,
        "outlet-synthetic|merchant-synthetic|outlet-synthetic|merchant-synthetic|outlet-synthetic|merchant-synthetic",
        `${site} sale-time scope persisted on checkout, order and request`,
      );
      const historyBefore = { a: rowState("a"), b: rowState("b") };
      const cashierLookup = await api(site, `/checkouts/${ctx.bearerCheckoutId}`, {
        bearer: tokenFor(site, "auth-cashier"),
      });
      expect(cashierLookup, 200, undefined, `${site} historical cashier lookup after shift move`);
      assert.deepEqual(cashierLookup.json, ctx.bearerSale, `${site} historical lookup returns original sale`);
      const managerLookup = await api(site, `/checkouts/${ctx.bearerCheckoutId}`, {
        bearer: tokenFor(site, "auth-manager"),
      });
      expect(managerLookup, 200, undefined, `${site} historical manager lookup after shift move`);
      assert.deepEqual(managerLookup.json, ctx.bearerSale, `${site} manager historical lookup matches`);
      const historicalExport = await api(site, "/reports/sales.csv", {
        bearer: tokenFor(site, "auth-manager"),
      });
      expect(historicalExport, 200, undefined, `${site} historical CSV after shift move`);
      assert.ok(
        historicalExport.text.includes(ctx.bearerSale.orderId),
        `${site} historical CSV still includes moved-shift sale`,
      );
      assert.ok(
        !historicalExport.text.includes(other.bearerSale.orderId),
        `${site} historical CSV still excludes foreign sale`,
      );
      const historicalReplay = await postSale(site, {
        bearer: tokenFor(site, "auth-cashier"),
        key: ctx.bearerKey,
        body: originalBearerBody,
      });
      expect(historicalReplay, 201, undefined, `${site} historical replay after shift move`);
      assert.deepEqual(historicalReplay.json, ctx.bearerSale, `${site} historical replay returns original receipt`);
      expectSqlError(
        site,
        `SET ROLE taukei_app; SELECT api_get_checkout_scoped('auth-other-outlet','127.0.0.1:3198',${lit(ctx.bearerCheckoutId)},'auth-outlet-manager',1,NULL,now());`,
        "CHECKOUT_NOT_FOUND",
        `${site} other outlet cannot see historical sale after shift move`,
      );
      expect(
        await postSale(site, {
          bearer: tokenFor(site, "auth-cashier"),
          key: `auth-moved-shift-${site}-${randomUUID()}`,
          body: makeSaleBody(randomUUID(), "auth-shift-cashier"),
        }),
        422,
        "SHIFT_UNAVAILABLE",
        `${site} new sale rejected on moved shift`,
      );
      const historyAfter = { a: rowState("a"), b: rowState("b") };
      assert.deepEqual(historyAfter.a, historyBefore.a, `${site} historical reads/write attempts leave A unchanged`);
      assert.deepEqual(historyAfter.b, historyBefore.b, `${site} historical reads/write attempts leave B unchanged`);
      historicalScopeProof = {
        shiftOutletDuringProof: "outlet-auth-other",
        persistedScope,
        cashierLookupStatus: cashierLookup.status,
        managerLookupStatus: managerLookup.status,
        replayStatus: historicalReplay.status,
        csvIncludesOwnSale: true,
        otherOutletLookupHidden: true,
        newSaleOnMovedShiftRejected: true,
        rowsUnchanged: true,
      };
    } finally {
      try {
        sql(site, "UPDATE shifts SET outlet_id='outlet-synthetic' WHERE id='auth-shift-cashier'");
      } finally {
        sql(site, "ALTER TABLE shifts ENABLE TRIGGER shifts_scope_guard");
      }
    }
    assert.equal(
      sql(site, "SELECT outlet_id FROM shifts WHERE id='auth-shift-cashier'"),
      "outlet-synthetic",
      `${site} historical fixture shift restored`,
    );
    for (const [label, statement] of [
      [
        "checkout outlet",
        `UPDATE checkouts SET outlet_id='outlet-auth-other' WHERE id=${lit(ctx.bearerCheckoutId)}`,
      ],
      [
        "checkout merchant",
        `UPDATE checkouts SET merchant_id='merchant-auth-other' WHERE id=${lit(ctx.bearerCheckoutId)}`,
      ],
      [
        "order outlet",
        `UPDATE orders SET outlet_id='outlet-auth-other' WHERE id=${lit(ctx.bearerSale.orderId)}`,
      ],
      [
        "request merchant",
        `UPDATE checkout_requests SET merchant_id='merchant-auth-other' WHERE idempotency_key=${lit(ctx.bearerKey)}`,
      ],
    ]) {
      expectSqlError(
        site,
        statement,
        label.startsWith("request") ? "IDEMPOTENCY_CONFLICT" : "CHECKOUT_OWNERSHIP_CONFLICT",
        `${site} immutable ${label}`,
      );
    }

    results[site] = {
      baselineCounts: negativeBefore,
      postAuthCounts: counts(site),
      cookieOrderId: cookieSale.json.orderId,
      csvLines: csvLines.length,
      sessions: Object.keys(session).length,
    };
    evidence[site].rowProof = {
      tables: COUNT_TABLES.length,
      before: negativeBefore,
      after: negativeAfter,
      unchanged: JSON.stringify(negativeBefore) === JSON.stringify(negativeAfter),
      probeRows,
    };
    evidence[site].positiveControl = positiveControl;
    evidence[site].foreignRowProof = foreignStoreProof;
    evidence[site].managerForeignCheckoutProof = managerForeignProof;
    evidence[site].jwtLifetimeProof = jwtLifetimeProof;
    evidence[site].sessionResilience = sessionResilience[site];
    evidence[site].bodyRejectProof = bodyRejectProof;
    evidence[site].deleteBodyRejectProof = deleteBodyRejectProof;
    evidence[site].replayScopeProof = replayScopeProof;
    evidence[site].historicalScopeProof = historicalScopeProof;
    evidence[site].csv = {
      lines: csvLines.length,
      header: csvLines[0],
      includedOwnOrders: [ctx.bearerSale.orderId, ctx.managerSale.orderId, cookieSale.json.orderId],
      excludedForeignOrders: [
        ctx.otherOrderId,
        ctx.otherMerchantOrderId,
        other.bearerSale.orderId,
        other.managerSale.orderId,
      ],
    };
    console.log(
      site,
      "auth boundaries passed: host, installation, membership, role, outlet, shift, bearer/cookie, CSRF, expiry/revocation and scoped CSV",
    );
    console.log(`AUTH_EVIDENCE ${site} ${JSON.stringify(evidence[site])}`);
  }
  assert.notEqual(results.a.cookieOrderId, results.b.cookieOrderId);
  return results;
}
