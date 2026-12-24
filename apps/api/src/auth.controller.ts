import {
  Controller,
  Delete,
  Get,
  HttpCode,
  Post,
  Req,
  Res,
} from "@nestjs/common";
import {
  ApiBearerAuth,
  ApiCreatedResponse,
  ApiExcludeController,
  ApiHeader,
  ApiNoContentResponse,
  ApiOkResponse,
  ApiOperation,
  ApiTags,
  ApiUnauthorizedResponse,
} from "@nestjs/swagger";
import { Response } from "express";
import { AuthService, SessionIdentity } from "./auth.service";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { ApiErrorDto, ApiProblem } from "./errors";

interface SessionResponse extends SessionIdentity {
  expiresAt: string;
  csrfToken: string;
}

@ApiExcludeController()
@ApiTags("auth")
@Controller("auth")
export class AuthController {
  constructor(private readonly auth: AuthService) {}

  @Get("identity")
  @RequireAuth("bearer")
  identity(
    @Req() request: AuthenticatedRequest,
    @Res({ passthrough: true }) response: Response,
  ): SessionIdentity {
    // A device can verify scope without creating a browser session or
    // trusting claims decoded from a token it was just given.
    const { id: staffId, role, merchantId, outletId, installationId } = request.staff!;
    response.setHeader("Cache-Control", "no-store");
    return { staffId, role, merchantId, outletId, installationId };
  }

  @Post("session")
  @RequireAuth("bearer")
  @HttpCode(201)
  @ApiBearerAuth("staffSession")
  @ApiOperation({
    summary: "Exchange a staff bearer token for an HTTP-only web session",
    description:
      "Bearer tokens are for mobile and service clients. The returned cookie is HttpOnly and SameSite=Strict; unsafe cookie requests must echo the returned CSRF token.",
  })
  @ApiCreatedResponse({ description: "Web session created" })
  @ApiUnauthorizedResponse({ type: ApiErrorDto })
  async createSession(
    @Req() request: AuthenticatedRequest,
    @Res({ passthrough: true }) response: Response,
  ): Promise<SessionResponse> {
    this.assertEmptySessionBody(request, "creation");
    const created = await this.auth.issueWebSession(request.staff!);
    response.setHeader("Set-Cookie", this.auth.sessionCookie(created.rawToken));
    response.setHeader("Cache-Control", "no-store");
    return {
      ...created.identity,
      expiresAt: created.expiresAt.toISOString(),
      csrfToken: created.csrfToken,
    };
  }

  private assertEmptySessionBody(
    request: AuthenticatedRequest,
    action: "creation" | "revocation",
  ): void {
    const body = request.body as unknown;
    const rawBody = request.rawBody;
    const isPlainObject = (value: unknown): value is Record<string, unknown> =>
      typeof value === "object" && value !== null && !Array.isArray(value);
    const hasParsedBody =
      body !== undefined && !(isPlainObject(body) && Object.keys(body).length === 0);
    let hasUnexpectedBytes = false;
    if (rawBody === undefined) {
      const length = Number(request.headers["content-length"] ?? "0");
      hasUnexpectedBytes =
        (Number.isFinite(length) && length > 0) ||
        request.headers["transfer-encoding"] !== undefined ||
        hasParsedBody;
    } else {
      const rawText = rawBody.toString("utf8");
      hasUnexpectedBytes =
        hasParsedBody || (rawBody.length > 0 && !/^\s*\{\s*\}\s*$/.test(rawText));
    }
    if (hasUnexpectedBytes) {
      throw new ApiProblem(
        "INVALID_SESSION_REQUEST",
        `Session ${action} does not accept a request body`,
        400,
      );
    }
  }

  @Get("session")
  @RequireAuth("cookie")
  @ApiOperation({ summary: "Read the current HTTP-only web session" })
  @ApiOkResponse({ description: "Current session identity and CSRF token" })
  @ApiUnauthorizedResponse({ type: ApiErrorDto })
  getSession(
    @Req() request: AuthenticatedRequest,
    @Res({ passthrough: true }) response: Response,
  ): SessionResponse {
    const staff = request.staff!;
    response.setHeader("Cache-Control", "no-store");
    return {
      staffId: staff.staffId,
      role: staff.role,
      merchantId: staff.merchantId,
      outletId: staff.outletId,
      installationId: staff.installationId,
      expiresAt: staff.sessionExpiresAt!,
      csrfToken: staff.csrfToken!,
    };
  }

  @Delete("session")
  @RequireAuth("cookie")
  @HttpCode(204)
  @ApiHeader({
    name: "X-CSRF-Token",
    required: true,
    description: "CSRF token returned when the session was created or read",
  })
  @ApiNoContentResponse({ description: "Session revoked and cookie cleared" })
  @ApiUnauthorizedResponse({ type: ApiErrorDto })
  async deleteSession(
    @Req() request: AuthenticatedRequest,
    @Res({ passthrough: true }) response: Response,
  ): Promise<void> {
    this.assertEmptySessionBody(request, "revocation");
    await this.auth.revokeWebSession(request.staff!);
    response.setHeader("Set-Cookie", this.auth.clearSessionCookie());
    response.setHeader("Cache-Control", "no-store");
  }
}
