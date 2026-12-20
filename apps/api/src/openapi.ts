import "reflect-metadata";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { NestFactory } from "@nestjs/core";
import { DocumentBuilder, SwaggerModule } from "@nestjs/swagger";
import { API_PREFIX } from "@taukei/contracts";
import { AppModule } from "./app.module";

async function generate(): Promise<void> {
  process.env.DATABASE_URL = "postgres://localhost/unused";
  process.env.INSTALLATION_ID = "schema";
  process.env.AUTH_JWT_SECRET = "schema-generation-only".repeat(2);
  process.env.API_ALLOWED_HOSTS = "127.0.0.1:3001";
  const app = await NestFactory.create(AppModule, { logger: false });
  app.setGlobalPrefix(API_PREFIX);
  const config = new DocumentBuilder()
    .setTitle("Taukei API")
    .setDescription(
      "Version 1 cash sale and checkout recovery contract. The source installation is authenticated by its isolated API endpoint and signing key; monetary values are integer Malaysian sen.",
    )
    .setVersion("1.0.0")
    .addBearerAuth({ type: "http", scheme: "bearer", bearerFormat: "JWT" }, "staffSession")
    .build();
  const document = SwaggerModule.createDocument(app, config);
  const outputPath = resolve(
    process.cwd(),
    process.env.OPENAPI_OUTPUT ?? "../../openapi/taukei-v1.json",
  );
  mkdirSync(dirname(outputPath), { recursive: true });
  writeFileSync(outputPath, `${JSON.stringify(document, null, 2)}\n`, "utf8");
  console.log(`Wrote OpenAPI v1 document to ${outputPath}`);
  await app.close();
}

void generate();
