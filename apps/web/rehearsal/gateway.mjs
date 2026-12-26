// Local synthetic operator console only. Staff credentials stay in this process.
import { request } from "node:https";
import { readFileSync } from "node:fs";
import { join } from "node:path";

export function gateway(dir, port) {
  if (!Number.isInteger(port) || port<1 || port>65535) throw Error("Invalid port");
  const read = file => readFileSync(join(dir,file));
  const tls={ca:read("ca.crt"),cert:read("till.crt"),key:read("till.key")};
  const credentials=new Map(["manager","kitchen","cashier"].map(role=>[
    role,read(role+".token").toString().trim()
  ]));
  async function command(staff, token, data) {
    const role=["advance","kitchen"].includes(data.action)?"kitchen":
      ["bills","settle"].includes(data.action)?"cashier":"manager";
    const headers=staff?{Authorization:"Bearer "+credentials.get(role)}:
      {"X-Table-Session":token??""};
    return new Promise((resolve,reject)=>{
      const req=request({
        ...tls,host:"127.0.0.1",port,agent:false,method:"POST",
        path:"/api/v1/table-lab/"+(staff?"staff":"guest"),
        headers:{...headers,"Content-Type":"application/json"},
        signal:AbortSignal.timeout(5000)
      },res=>{
        let raw="";
        res.setEncoding("utf8");
        res.on("data",chunk=>{raw+=chunk});
        res.on("error",reject);
        res.on("end",()=>{
          try {
            if([401,403].includes(res.statusCode))
              throw Object.assign(Error(staff?"Access denied":"Table session ended. Ask for a new code."),{status:res.statusCode});
            const body=JSON.parse(raw);
            if(res.statusCode!==201)throw Object.assign(Error(body.message||"Table unavailable"),{status:res.statusCode});
            resolve(body);
          } catch(e){reject(e)}
        });
      });
      req.on("error",reject);
      req.end(JSON.stringify(data));
    });
  }
  return {command,close(){}};
}
