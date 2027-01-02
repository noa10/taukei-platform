import { checkProduction, syntheticIntegratedEnabled } from "./config";
import { deviceGate } from "./device";
import "reflect-metadata";
import { ValidationPipe } from "@nestjs/common";
import { NestFactory } from "@nestjs/core";
import { DocumentBuilder, SwaggerModule } from "@nestjs/swagger";
import { API_PREFIX } from "@taukei/contracts";
import { AppModule } from "./app.module";
import { APP_CONFIG, AppConfig } from "./config";
import { ProblemFilter } from "./errors";

async function bootstrap(): Promise<void> {
  checkProduction(process.env, false);
  const gate = deviceGate(process.env);
  if ((syntheticIntegratedEnabled || process.env.TAUKEI_REQUIRE_TLS || process.env.TAUKEI_DRAWER === "synthetic") && !gate)
    throw new Error("Client TLS credentials required");
  const app = await NestFactory.create(AppModule, {
    logger: ["log", "warn", "error"],
    rawBody: true,
    httpsOptions: gate?.httpsOptions,
  });
  if (gate) app.use(gate.verify);
  const config = app.get<AppConfig>(APP_CONFIG);
  app.setGlobalPrefix(API_PREFIX);
  app.useGlobalPipes(
    new ValidationPipe({
      transform: true,
      whitelist: true,
      forbidNonWhitelisted: true,
      forbidUnknownValues: true,
    }),
  );
  app.useGlobalFilters(new ProblemFilter());
  app.enableShutdownHooks();

  if (config.nodeEnv !== "production") {
    const openApiConfig = new DocumentBuilder()
      .setTitle("Taukei API")
      .setDescription("Version 1 cash sale and checkout recovery contract")
      .setVersion("1.0.0")
      .addBearerAuth({ type: "http", scheme: "bearer", bearerFormat: "JWT" }, "staffSession")
      .build();
    const document = SwaggerModule.createDocument(app, openApiConfig);
    SwaggerModule.setup("api/v1/docs", app, document);
  }

  await app.listen(config.port, process.env.API_HOST ?? "127.0.0.1");
  console.log(
    JSON.stringify({
      event: "api_started",
      port: config.port,
      installationId: config.installationId,
    }),
  );
}

void bootstrap();
