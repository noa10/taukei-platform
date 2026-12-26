import {Body,Controller,Header,Inject,Post,Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {Public,RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {APP_CONFIG,AppConfig} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem} from "./errors";

const {initial,apply}=require("./table-engine.cjs");

@ApiExcludeController()
@Controller("table-lab")
export class TableController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Post("staff")
  @RequireAuth("bearer")
  @Header("Cache-Control","no-store")
  staff(@Req() req:AuthenticatedRequest,@Body() data:unknown){
    return this.run(req,data,true);
  }

  @Public()
  @Post("guest")
  @Header("Cache-Control","no-store")
  guest(@Req() req:AuthenticatedRequest,@Body() data:unknown){
    return this.run(req,data,false);
  }

  private async run(req:AuthenticatedRequest,data:unknown,staff:boolean){
    if(process.env.TAUKEI_TABLE_LAB!=="synthetic"||process.env.TAUKEI_STRICT!=="required"||
       !process.env.TAUKEI_MTLS_PINS||process.env.NODE_ENV==="production")
      throw new ApiProblem("DISABLED","Table rehearsal disabled",404);
    const action=(data as {action?:unknown})?.action;
    const token=req.headers["x-table-session"];
    if(typeof action!=="string"||(!staff&&(typeof token!=="string"||!token)))
      throw new ApiProblem("INVALID_COMMAND","Invalid command",400);
    const actor=staff?req.staff!.id:null;
    const site=this.config.installationId;
    return this.db.transaction(async client=>{
      if(!await this.db.ready(client))throw new ApiProblem("UNAVAILABLE","Register not ready",503);
      const {rows:[row]}=await client.query("SELECT public.lab_open($1,$2,$3,$4,$5) AS doc",
        [site,req.headers.host?.toLowerCase(),actor,staff?req.staff!.sessionVersion:null,action]);
      if(!row.doc)throw new ApiProblem("FORBIDDEN","Staff or table scope denied",403);
      const doc=row.doc.revision?row.doc:initial();
      const count=doc.payments.length;
      let result;
      try{
        result=apply(doc,staff,token,data,Date.now,actor);
      }catch(err){
        const failure=err as {status?:number,message:string};
        if(!failure.status)throw new ApiProblem("INVALID_COMMAND","Invalid command",400);
        throw new ApiProblem("TABLE_CONFLICT",failure.message,failure.status);
      }
      if(!["view","kitchen","bills","quote"].includes(action))
        await client.query("SELECT public.lab_store($1,$2,$3,$4,$5,$6,$7)",[site,req.headers.host?.toLowerCase(),staff?req.staff!.sessionVersion:null,action,doc,actor,doc.payments[count]??null]);
      if(!await this.db.ready(client))throw new ApiProblem("UNAVAILABLE","Register not ready",503);
      if(staff&&action==="view")return {menu:doc.menu,generations:doc.generations,sessions:doc.sessions,revision:doc.revision,time:result.time};
      return result;
    });
  }
}
