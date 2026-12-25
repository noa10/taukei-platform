import {
  CanActivate,
  ExecutionContext,
  Inject,
  Injectable,
} from "@nestjs/common";
import { Reflector } from "@nestjs/core";
import { Request } from "express";
import { AuthMode, AuthService, AuthedStaff } from "./auth.service";
import { APP_CONFIG, AppConfig } from "./config";
import { AUTH_MODE, PUBLIC_ROUTE } from "./auth.decorators";
import { ApiProblem } from "./errors";

export interface AuthenticatedRequest extends Request {
  staff?: AuthedStaff;
  rawBody?: Buffer;
}

const FORBIDDEN_OVERRIDE_HEADERS = [
  "x-merchant-id",
  "x-outlet-id",
  "x-role",
  "x-staff-role",
  "x-staff-id",
  "x-installation-id",
  "x-forwarded-host",
  "forwarded",
];
const FORBIDDEN_OVERRIDE_QUERY = new Set([
  "merchantId",
  "merchant_id",
  "outletId",
  "outlet_id",
  "role",
  "staffId",
  "staff_id",
  "installationId",
  "installation_id",
]);

import { DatabaseService } from "./database.service";

@Injectable()
export class AuthGuard implements CanActivate {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly reflector: Reflector,
    private readonly database: DatabaseService,
    private readonly auth: AuthService,
  ) {}

  async canActivate(context: ExecutionContext): Promise<boolean> {
    const request = context.switchToHttp().getRequest<AuthenticatedRequest>();
    this.assertHost(request);
    this.assertNoOverrides(request);

    const isPublic = this.reflector.getAllAndOverride<boolean>(PUBLIC_ROUTE, [
      context.getHandler(),
      context.getClass(),
    ]);
    if (isPublic) return true;

    const mode =
      this.reflector.getAllAndOverride<AuthMode>(AUTH_MODE, [
        context.getHandler(),
        context.getClass(),
      ]) ?? "either";
    const staff = await this.auth.authenticate(
      {
        authorization: request.headers.authorization,
        cookie: request.headers.cookie,
        csrf: request.headers["x-csrf-token"],
        method: request.method,
        host: this.normalizedHost(request),
      },
      mode,
    );
    if (process.env.TAUKEI_STRICT === "required" && !await this.database.ready())
      throw new ApiProblem("DATABASE_UNAVAILABLE","Register not ready",503);
    request.staff = staff;
    return true;
  }

  private normalizedHost(request: Request): string {
    return (request.headers.host ?? "").trim().toLowerCase();
  }

  private assertHost(request: Request): void {
    const host = this.normalizedHost(request);
    if (!host || !this.config.allowedHosts.includes(host)) {
      throw new ApiProblem(
        "HOST_NOT_ALLOWED",
        "This host is not bound to the installation",
        421,
      );
    }
  }

  private assertNoOverrides(request: Request): void {
    for (const header of FORBIDDEN_OVERRIDE_HEADERS) {
      if (request.headers[header] !== undefined) {
        throw new ApiProblem(
          "BOUNDARY_OVERRIDE_REJECTED",
          "Merchant, outlet, staff, role and forwarding overrides are not accepted",
          400,
        );
      }
    }
    for (const key of Object.keys(request.query)) {
      if (FORBIDDEN_OVERRIDE_QUERY.has(key)) {
        throw new ApiProblem(
          "BOUNDARY_OVERRIDE_REJECTED",
          "Merchant, outlet, staff and role overrides are not accepted",
          400,
        );
      }
    }
  }
}
