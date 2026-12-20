import { Controller, Get, Inject, ServiceUnavailableException } from "@nestjs/common";
import { ApiOkResponse, ApiOperation, ApiServiceUnavailableResponse, ApiTags } from "@nestjs/swagger";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";
import { ApiErrorDto } from "./errors";
import { Public } from "./auth.decorators";

export interface InstallationHealth {
  service: "api";
  status: "ready";
  installationId: string;
  brandName: string;
}

@ApiTags("health")
@Public()
@Controller("health")
export class HealthController {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly database: DatabaseService,
  ) {}

  @Get("live")
  @ApiOperation({ summary: "Process liveness probe" })
  @ApiOkResponse({ schema: { example: { status: "ok", service: "api" } } })
  live(): { status: "ok"; service: "api" } {
    return { status: "ok", service: "api" };
  }

  @Get("ready")
  @ApiOperation({ summary: "Database readiness and installation identity" })
  @ApiOkResponse({
    schema: {
      example: {
        service: "api",
        status: "ready",
        installationId: "site-a",
        brandName: "Warung Alpha",
      },
    },
  })
  @ApiServiceUnavailableResponse({ type: ApiErrorDto, description: "Database is unavailable" })
  async ready(): Promise<InstallationHealth> {
    if (!(await this.database.ready())) {
      throw new ServiceUnavailableException("Database is unavailable");
    }
    return {
      service: "api",
      status: "ready",
      installationId: this.config.installationId,
      brandName: this.config.brandName,
    };
  }
}
