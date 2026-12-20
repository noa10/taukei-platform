import { SetMetadata } from "@nestjs/common";
import { AuthMode } from "./auth.service";

export const PUBLIC_ROUTE = "taukei:public-route";
export const AUTH_MODE = "taukei:auth-mode";

export const Public = (): MethodDecorator & ClassDecorator =>
  SetMetadata(PUBLIC_ROUTE, true);

export const RequireAuth = (mode: AuthMode): MethodDecorator & ClassDecorator =>
  SetMetadata(AUTH_MODE, mode);
