import { createHmac, timingSafeEqual } from "node:crypto";
import { Inject, Injectable } from "@nestjs/common";
import { ApiProblem } from "./errors";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";

interface TokenPayload {
  sub: string;
  iss: string;
  aud: string;
  exp: number;
  iat: number;
  sv: number;
}

export interface AuthedStaff {
  id: string;
  role: "cashier" | "manager" | "owner";
}

@Injectable()
export class AuthService {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly database: DatabaseService,
  ) {}

  async authorize(authorization: string | undefined): Promise<AuthedStaff> {
    if (!authorization?.startsWith("Bearer ")) {
      throw new ApiProblem("UNAUTHENTICATED", "A valid staff bearer token is required", 401);
    }
    const claims = this.verify(authorization.slice(7).trim());
    const rows = await this.database.query<{
      id: string;
      role: AuthedStaff["role"];
      active: boolean;
      session_version: number;
    }>(
      "SELECT id, role, active, session_version FROM staff WHERE id = $1",
      [claims.sub],
    );
    const staff = rows[0];
    if (!staff || !staff.active || staff.session_version !== claims.sv) {
      throw new ApiProblem("SESSION_REVOKED", "This staff session is no longer active", 401);
    }
    return { id: staff.id, role: staff.role };
  }

  private verify(token: string): TokenPayload {
    const parts = token.split(".");
    if (parts.length !== 3) this.invalid();
    const [encodedHeader, encodedPayload, signature] = parts;
    const expected = createHmac("sha256", this.config.authJwtSecret)
      .update(`${encodedHeader}.${encodedPayload}`)
      .digest();
    const actual = Buffer.from(signature, "base64url");
    if (actual.length !== expected.length || !timingSafeEqual(actual, expected)) this.invalid();
    let header: { alg?: string; typ?: string };
    let payload: TokenPayload;
    try {
      header = JSON.parse(Buffer.from(encodedHeader, "base64url").toString("utf8"));
      payload = JSON.parse(Buffer.from(encodedPayload, "base64url").toString("utf8"));
    } catch {
      this.invalid();
    }
    const now = Math.floor(Date.now() / 1000);
    if (
      header.alg !== "HS256" ||
      header.typ !== "JWT" ||
      payload.iss !== this.config.authIssuer ||
      payload.aud !== this.config.authAudience ||
      !Number.isInteger(payload.exp) ||
      payload.exp <= now ||
      payload.exp > now + 60 * 60 * 24 * 30 ||
      typeof payload.sub !== "string" ||
      !Number.isInteger(payload.sv)
    ) {
      this.invalid();
    }
    return payload;
  }

  private invalid(): never {
    throw new ApiProblem("INVALID_SESSION", "The staff session is invalid or expired", 401);
  }
}
