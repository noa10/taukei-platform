import { ArgumentsHost, Catch, ExceptionFilter, HttpException, HttpStatus } from "@nestjs/common";
import { Response } from "express";
import { ApiProperty } from "@nestjs/swagger";

export class ApiErrorDto {
  @ApiProperty()
  code: string;

  @ApiProperty()
  message: string;

  @ApiProperty({ type: "integer" })
  statusCode: number;
}

export class ApiProblem extends HttpException {
  constructor(
    public readonly code: string,
    message: string,
    status: HttpStatus,
  ) {
    super({ code, message, statusCode: status }, status);
  }
}

const DATABASE_ERROR_STATUS: Record<string, HttpStatus> = {
  INVALID_CART: HttpStatus.BAD_REQUEST,
  QUOTE_CHANGED: HttpStatus.CONFLICT,
  DRAWER_HOLD: HttpStatus.CONFLICT,
  IDEMPOTENCY_CONFLICT: HttpStatus.CONFLICT,
  IDEMPOTENCY_KEY_RETIRED: HttpStatus.CONFLICT,
  CHECKOUT_ALREADY_PAID: HttpStatus.CONFLICT,
  CHECKOUT_OWNERSHIP_CONFLICT: HttpStatus.CONFLICT,
  REQUEST_INCOMPLETE: HttpStatus.CONFLICT,
  TICKET_REVISION_CONFLICT: HttpStatus.CONFLICT,
  TICKET_NOT_FOUND: HttpStatus.NOT_FOUND,
  CHECKOUT_NOT_FOUND: HttpStatus.NOT_FOUND,
  SESSION_REVOKED: HttpStatus.UNAUTHORIZED,
  INVALID_SESSION: HttpStatus.UNAUTHORIZED,
  STAFF_UNAVAILABLE: HttpStatus.FORBIDDEN,
  STAFF_FORBIDDEN: HttpStatus.FORBIDDEN,
  INSTALLATION_UNAVAILABLE: HttpStatus.FORBIDDEN,
  ROLE_FORBIDDEN: HttpStatus.FORBIDDEN,
  HOST_NOT_ALLOWED: HttpStatus.MISDIRECTED,
  INVALID_AUTH_CONTEXT: HttpStatus.BAD_REQUEST,
  INVALID_SESSION_TTL: HttpStatus.BAD_REQUEST,
  INVALID_SESSION_TOKEN: HttpStatus.BAD_REQUEST,
  INVALID_INSTALLATION_BINDING: HttpStatus.BAD_REQUEST,
  SHIFT_UNAVAILABLE: HttpStatus.UNPROCESSABLE_ENTITY,
  PRODUCT_UNAVAILABLE: HttpStatus.UNPROCESSABLE_ENTITY,
  MODIFIER_UNAVAILABLE: HttpStatus.UNPROCESSABLE_ENTITY,
  PAYMENT_METHOD_UNAVAILABLE: HttpStatus.UNPROCESSABLE_ENTITY,
  INSUFFICIENT_TENDER: HttpStatus.UNPROCESSABLE_ENTITY,
  EMPTY_SALE: HttpStatus.BAD_REQUEST,
  INVALID_ITEM: HttpStatus.BAD_REQUEST,
  INVALID_QUANTITY: HttpStatus.BAD_REQUEST,
  INVALID_MODIFIER: HttpStatus.BAD_REQUEST,
  INVALID_IDEMPOTENCY_KEY: HttpStatus.BAD_REQUEST,
  INVALID_FINGERPRINT: HttpStatus.BAD_REQUEST,
  INVALID_CHECKOUT_ID: HttpStatus.BAD_REQUEST,
  INVALID_WORKER_CLAIM: HttpStatus.BAD_REQUEST,
};

export function problemForDatabaseError(error: unknown): ApiProblem | undefined {
  if (!error || typeof error !== "object") return undefined;
  const code = (error as { code?: string }).code;
  const message = (error as { message?: string }).message?.split("\n")[0] ?? "";
  if (code !== "P0001" || !(message in DATABASE_ERROR_STATUS)) return undefined;
  return new ApiProblem(message, message.toLowerCase().replaceAll("_", " "), DATABASE_ERROR_STATUS[message]);
}

@Catch()
export class ProblemFilter implements ExceptionFilter {
  catch(error: unknown, host: ArgumentsHost): void {
    const response = host.switchToHttp().getResponse<Response>();
    if (error instanceof ApiProblem) {
      response.status(error.getStatus()).json({
        code: error.code,
        message: error.message,
        statusCode: error.getStatus(),
      });
      return;
    }
    if (error instanceof HttpException) {
      const status = error.getStatus();
      const payload = error.getResponse();
      if (typeof payload === "object" && payload && "message" in payload) {
        const raw = (payload as { message: unknown }).message;
        response.status(status).json({
          code: status === HttpStatus.BAD_REQUEST ? "VALIDATION_ERROR" : "HTTP_ERROR",
          message: Array.isArray(raw) ? raw.join("; ") : String(raw),
          statusCode: status,
        });
        return;
      }
      response.status(status).json({
        code: "HTTP_ERROR",
        message: error.message,
        statusCode: status,
      });
      return;
    }
    const databaseProblem = problemForDatabaseError(error);
    if (databaseProblem) {
      this.catch(databaseProblem, host);
      return;
    }
    console.error("Unhandled API error", error);
    response.status(HttpStatus.INTERNAL_SERVER_ERROR).json({
      code: "INTERNAL_ERROR",
      message: "An unexpected error occurred",
      statusCode: HttpStatus.INTERNAL_SERVER_ERROR,
    });
  }
}
