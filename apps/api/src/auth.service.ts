import { createHash, createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import { Inject, Injectable } from "@nestjs/common";
import { API_PREFIX } from "@taukei/contracts";
import { ApiProblem } from "./errors";
import { APP_CONFIG, AppConfig, strictCatalogCashEnabled } from "./config";
import { DatabaseService } from "./database.service";

export type StaffRole = "cashier" | "manager" | "owner";
export type AuthMode = "bearer" | "cookie" | "either";

interface TokenPayload {
  sub: string;
  iss: string;
  aud: string;
  exp: number;
  iat: number;
  sv: number;
  inst: string;
}

interface ContextFromDb {
  staffId: string;
  role: StaffRole;
  merchantId: string;
  outletId: string;
  installationId: string;
  sessionVersion: number;
  sessionExpiresAt: string | null;
}

export interface AuthenticationInput {
  authorization?: string;
  cookie?: string;
  csrf?: string | string[];
  method: string;
  host: string;
}

export interface AuthedStaff extends ContextFromDb {
  id: string;
  host: string;
  authMethod: "bearer" | "cookie";
  sessionHash: string | null;
  csrfToken?: string;
}

// Private, identity-keyed evidence from the already authenticated bearer.
// No property is added to the principal, no token is retained, and there is
// no setter or value derived from a header/body/query or a second JWT parse.
const verifiedBearerExpiries = new WeakMap<AuthedStaff, number>();
export function verifiedBearerExpiry(staff: AuthedStaff | undefined): number | undefined {
  return staff?.authMethod === "bearer" ? verifiedBearerExpiries.get(staff) : undefined;
}

export interface SessionIdentity {
  staffId: string;
  role: StaffRole;
  merchantId: string;
  outletId: string;
  installationId: string;
}

const SAFE_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);
const TOKEN_CLAIMS = new Set(["sub", "iss", "aud", "exp", "iat", "sv", "inst"]);
const MAX_TOKEN_LIFETIME_SECONDS = 60 * 60 * 24 * 30;
const STAFF_ROLES = new Set<StaffRole>(["cashier", "manager", "owner"]);

@Injectable()
export class AuthService {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly database: DatabaseService,
  ) {}

  get sessionCookieName(): string {
    return `taukei_session_${this.config.installationId}`;
  }

  now(): Date {
    return this.config.testClockIso ? new Date(this.config.testClockIso) : new Date();
  }

  async authenticate(input: AuthenticationInput, mode: AuthMode): Promise<AuthedStaff> {
    const hasAuthorization = input.authorization !== undefined;

    if (mode === "bearer") {
      // Bearer-only routes never derive identity from a cookie. In particular,
      // session creation must ignore a stale, malformed or foreign cookie so a
      // caller with a valid bearer can reauthenticate and overwrite it.
      if (!hasAuthorization) {
        throw new ApiProblem("UNAUTHENTICATED", "A valid staff bearer token is required", 401);
      }
      return this.authenticateBearer(input.authorization as string, input.host);
    }
    const cookieToken = this.readSessionCookie(input.cookie);
    if (mode === "cookie") {
      if (hasAuthorization) {
        throw new ApiProblem(
          "AMBIGUOUS_AUTHENTICATION",
          "Send either a bearer token or a web session cookie, not both",
          400,
        );
      }
      if (cookieToken === undefined) {
        throw new ApiProblem("UNAUTHENTICATED", "A valid web session cookie is required", 401);
      }
      return this.authenticateCookie(cookieToken, input);
    }
    if (hasAuthorization && cookieToken !== undefined) {
      throw new ApiProblem(
        "AMBIGUOUS_AUTHENTICATION",
        "Send either a bearer token or a web session cookie, not both",
        400,
      );
    }
    if (hasAuthorization) {
      return this.authenticateBearer(input.authorization as string, input.host);
    }
    if (cookieToken !== undefined) {
      return this.authenticateCookie(cookieToken, input);
    }
    throw new ApiProblem("UNAUTHENTICATED", "A valid staff session is required", 401);
  }

  private async authenticateBearer(authorization: string, host: string): Promise<AuthedStaff> {
    if (!authorization.startsWith("Bearer ")) this.invalidToken();
    const token = authorization.slice(7).trim();
    if (!token || /\s/.test(token)) this.invalidToken();
    const claims = this.verifyToken(token);
    const rows = await this.database.query<{ context: unknown }>(
      `SELECT api_authorize_bearer($1::text, $2::text, $3::text, $4::integer, $5::timestamptz) AS context`,
      [this.config.installationId, host, claims.sub, claims.sv, this.now().toISOString()],
    );
    const context = this.parseContext(rows[0]?.context);
    const staff: AuthedStaff = {
      ...context,
      id: context.staffId,
      host,
      authMethod: "bearer",
      sessionHash: null,
    };
    if (strictCatalogCashEnabled) verifiedBearerExpiries.set(staff, claims.exp);
    return staff;
  }

  private async authenticateCookie(
    rawToken: string,
    input: AuthenticationInput,
  ): Promise<AuthedStaff> {
    if (rawToken.length < 20 || rawToken.length > 512 || !/^[A-Za-z0-9_-]+$/.test(rawToken)) {
      throw new ApiProblem("SESSION_REVOKED", "This web session is no longer active", 401);
    }
    const tokenHash = createHash("sha256").update(rawToken, "utf8").digest("hex");
    const rows = await this.database.query<{ context: unknown }>(
      `SELECT api_resolve_web_session($1::text, $2::text, $3::text, $4::timestamptz) AS context`,
      [this.config.installationId, input.host, tokenHash, this.now().toISOString()],
    );
    const context = this.parseContext(rows[0]?.context);
    const csrfToken = this.csrfForToken(rawToken);
    if (!SAFE_METHODS.has(input.method.toUpperCase())) {
      this.assertCsrf(input.csrf, csrfToken);
    }
    return {
      ...context,
      id: context.staffId,
      host: input.host,
      authMethod: "cookie",
      sessionHash: tokenHash,
      csrfToken,
    };
  }

  async issueWebSession(staff: AuthedStaff): Promise<{
    rawToken: string;
    csrfToken: string;
    expiresAt: Date;
    identity: SessionIdentity;
  }> {
    if (staff.authMethod !== "bearer") {
      throw new ApiProblem("UNAUTHENTICATED", "A bearer token is required to create a web session", 401);
    }
    const rawToken = randomBytes(32).toString("base64url");
    const tokenHash = createHash("sha256").update(rawToken, "utf8").digest("hex");
    const now = this.now();
    const expiresAt = new Date(now.getTime() + this.config.authSessionTtlSeconds * 1000);
    const rows = await this.database.guardedQuery<{ context: unknown }>(
      `SELECT api_create_web_session(
        $1::text, $2::text, $3::text, $4::integer, $5::text, $6::timestamptz, $7::timestamptz
      ) AS context`,
      [
        this.config.installationId,
        staff.host,
        staff.id,
        staff.sessionVersion,
        tokenHash,
        expiresAt.toISOString(),
        now.toISOString(),
      ],
    );
    const context = this.parseContext(rows[0]?.context);
    return {
      rawToken,
      csrfToken: this.csrfForToken(rawToken),
      expiresAt,
      identity: {
        staffId: context.staffId,
        role: context.role,
        merchantId: context.merchantId,
        outletId: context.outletId,
        installationId: context.installationId,
      },
    };
  }

  async revokeWebSession(staff: AuthedStaff): Promise<boolean> {
    if (staff.authMethod !== "cookie" || !staff.sessionHash) {
      throw new ApiProblem("UNAUTHENTICATED", "A web session is required", 401);
    }
    const rows = await this.database.guardedQuery<{ revoked: boolean }>(
      `SELECT api_revoke_web_session($1::text, $2::text, $3::text, $4::timestamptz) AS revoked`,
      [this.config.installationId, staff.host, staff.sessionHash, this.now().toISOString()],
    );
    return rows[0]?.revoked === true;
  }

  sessionCookie(rawToken: string): string {
    const attributes = [
      `${this.sessionCookieName}=${rawToken}`,
      "HttpOnly",
      "SameSite=Strict",
      `Path=/${API_PREFIX}`,
      `Max-Age=${this.config.authSessionTtlSeconds}`,
    ];
    if (this.config.authCookieSecure) attributes.push("Secure");
    return attributes.join("; ");
  }

  clearSessionCookie(): string {
    const attributes = [
      `${this.sessionCookieName}=`,
      "HttpOnly",
      "SameSite=Strict",
      `Path=/${API_PREFIX}`,
      "Max-Age=0",
      "Expires=Thu, 01 Jan 1970 00:00:00 GMT",
    ];
    if (this.config.authCookieSecure) attributes.push("Secure");
    return attributes.join("; ");
  }

  private readSessionCookie(cookieHeader: string | undefined): string | undefined {
    if (!cookieHeader) return undefined;
    const matches: string[] = [];
    for (const part of cookieHeader.split(";")) {
      const separator = part.indexOf("=");
      if (separator < 0) continue;
      if (part.slice(0, separator).trim() !== this.sessionCookieName) continue;
      const value = part.slice(separator + 1).trim();
      if (value) matches.push(value);
    }
    if (matches.length > 1) {
      throw new ApiProblem("AMBIGUOUS_AUTHENTICATION", "Multiple session cookies were supplied", 400);
    }
    return matches[0];
  }

  private csrfForToken(rawToken: string): string {
    return createHmac("sha256", this.config.authJwtSecret)
      .update(`taukei-csrf-v1\0${rawToken}`, "utf8")
      .digest("base64url");
  }

  private assertCsrf(header: string | string[] | undefined, expected: string): void {
    if (header === undefined || header === "") {
      throw new ApiProblem("CSRF_REQUIRED", "X-CSRF-Token is required for cookie-authenticated changes", 403);
    }
    if (typeof header !== "string") {
      throw new ApiProblem("CSRF_INVALID", "The CSRF token is invalid", 403);
    }
    const actualBytes = Buffer.from(header, "utf8");
    const expectedBytes = Buffer.from(expected, "utf8");
    if (
      actualBytes.length !== expectedBytes.length ||
      !timingSafeEqual(actualBytes, expectedBytes)
    ) {
      throw new ApiProblem("CSRF_INVALID", "The CSRF token is invalid", 403);
    }
  }

  private parseContext(value: unknown): ContextFromDb {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw new ApiProblem("INTERNAL_ERROR", "The authorization context was unavailable", 500);
    }
    const context = value as Record<string, unknown>;
    if (
      typeof context.staffId !== "string" ||
      typeof context.role !== "string" ||
      !STAFF_ROLES.has(context.role as StaffRole) ||
      typeof context.merchantId !== "string" ||
      typeof context.outletId !== "string" ||
      typeof context.installationId !== "string" ||
      context.installationId !== this.config.installationId ||
      !Number.isInteger(context.sessionVersion)
    ) {
      throw new ApiProblem("INTERNAL_ERROR", "The authorization context was invalid", 500);
    }
    const sessionExpiresAt =
      context.sessionExpiresAt === null || context.sessionExpiresAt === undefined
        ? null
        : typeof context.sessionExpiresAt === "string"
          ? context.sessionExpiresAt
          : undefined;
    if (sessionExpiresAt === undefined) {
      throw new ApiProblem("INTERNAL_ERROR", "The authorization context was invalid", 500);
    }
    return {
      staffId: context.staffId,
      role: context.role as StaffRole,
      merchantId: context.merchantId,
      outletId: context.outletId,
      installationId: context.installationId,
      sessionVersion: context.sessionVersion as number,
      sessionExpiresAt,
    };
  }

  private verifyToken(token: string): TokenPayload {
    const parts = token.split(".");
    if (parts.length !== 3 || !/^[A-Za-z0-9_-]{43}$/.test(parts[2])) this.invalidToken();
    const [encodedHeader, encodedPayload, signature] = parts;
    const expected = createHmac("sha256", this.config.authJwtSecret)
      .update(`${encodedHeader}.${encodedPayload}`, "utf8")
      .digest();
    const actual = Buffer.from(signature, "base64url");
    if (actual.length !== expected.length || !timingSafeEqual(actual, expected)) {
      this.invalidToken();
    }
    let header: Record<string, unknown>;
    let payload: Record<string, unknown>;
    try {
      const parsedHeader: unknown = JSON.parse(Buffer.from(encodedHeader, "base64url").toString("utf8"));
      const parsedPayload: unknown = JSON.parse(Buffer.from(encodedPayload, "base64url").toString("utf8"));
      if (
        !parsedHeader ||
        typeof parsedHeader !== "object" ||
        Array.isArray(parsedHeader) ||
        !parsedPayload ||
        typeof parsedPayload !== "object" ||
        Array.isArray(parsedPayload)
      ) {
        this.invalidToken();
      }
      header = parsedHeader as Record<string, unknown>;
      payload = parsedPayload as Record<string, unknown>;
    } catch {
      this.invalidToken();
    }
    const now = Math.floor(this.now().getTime() / 1000);
    if (
      header.alg !== "HS256" ||
      header.typ !== "JWT" ||
      Object.keys(header).some((key) => key !== "alg" && key !== "typ") ||
      Object.keys(payload).length !== TOKEN_CLAIMS.size ||
      Object.keys(payload).some((key) => !TOKEN_CLAIMS.has(key)) ||
      payload.iss !== this.config.authIssuer ||
      payload.aud !== this.config.authAudience ||
      payload.inst !== this.config.installationId ||
      !Number.isInteger(payload.exp) ||
      !Number.isInteger(payload.iat) ||
      (payload.exp as number) <= now ||
      (payload.exp as number) - (payload.iat as number) > MAX_TOKEN_LIFETIME_SECONDS ||
      (payload.iat as number) > now + 60 ||
      (payload.exp as number) <= (payload.iat as number) ||
      typeof payload.sub !== "string" ||
      payload.sub.length < 1 ||
      payload.sub.length > 128 ||
      !Number.isInteger(payload.sv) ||
      (payload.sv as number) < 1
    ) {
      this.invalidToken();
    }
    return payload as unknown as TokenPayload;
  }

  private invalidToken(): never {
    throw new ApiProblem("INVALID_SESSION", "The staff session is invalid or expired", 401);
  }
}
