// Private TLS fixture for testing the browser adapter separately from Compose.
import {createServer} from "node:https";
import {readFileSync,writeFileSync} from "node:fs";
import {once} from "node:events";
import assert from "node:assert/strict";
import {gateway} from "./gateway.mjs";
import {shop} from "./service.mjs";

export async function fixture(dir){
  const store=shop();
  const read=f=>readFileSync(dir+"/"+f);
  const roles=new Set();
  const server=createServer({
    ca:read("ca.crt"),key:read("server.key"),cert:read("server.crt"),
    requestCert:true,rejectUnauthorized:true
  },async(req,res)=>{
    assert.equal(req.socket.getPeerCertificate().subject.CN,"till");
    const staff=req.url==="/api/v1/table-lab/staff";
    if(!staff)assert.equal(req.url,"/api/v1/table-lab/guest");
    let text="";
    for await(const chunk of req)text+=chunk;
    const d=JSON.parse(text);
    const role=["advance","kitchen"].includes(d.action)?"kitchen":
      ["settle","bills"].includes(d.action)?"cashier":"manager";
    assert.equal(req.headers.authorization,staff?"Bearer fixture-"+role:undefined);
    roles.add(staff?role:"guest");
    try{
      const result=store.command(staff,req.headers["x-table-session"],d);
      if(staff&&d.action==="view")delete result.drawer;
      res.writeHead(201).end(JSON.stringify(result));
    }catch(e){res.writeHead(e.status??500).end(JSON.stringify({message:e.message}))}
  });
  for(const role of ["kitchen","cashier","manager"])
    writeFileSync(dir+"/"+role+".token","fixture-"+role,{flag:"wx"});
  server.listen(0,"127.0.0.1");
  await once(server,"listening");
  const adapter=gateway(dir,server.address().port);
  return {...adapter,close(){
    server.close();
    store.close();
    assert.equal(roles.size,4);
  }};
}
