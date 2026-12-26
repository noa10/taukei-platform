import { createHmac } from "node:crypto";

export function token(secret, installationId, staffId = "staff-cashier-a", sessionVersion = 1) {
  if (!installationId) throw new Error("installationId is required");
  const encode = value => Buffer.from(JSON.stringify(value)).toString("base64url");
  const now = Math.floor(Date.now()/1000);
  const data = encode({alg:"HS256",typ:"JWT"})+"."+encode({
    sub:staffId,iss:"taukei-local-auth",aud:"taukei-api",sv:sessionVersion,iat:now,exp:now+3600,inst:installationId
  });
  return data+"."+createHmac("sha256",secret).update(data).digest("base64url");
}
