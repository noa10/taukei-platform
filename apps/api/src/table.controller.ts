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
      if (["jobs","claim","stop","reprint"].includes(action)) {
        if (!staff || !["manager","owner"].includes(req.staff!.role))
          throw new ApiProblem("FORBIDDEN","Manager required",403);
        const {target,requestId,reason}=data as Record<string,unknown>;
        const uuid=(v:unknown)=>typeof v==="string" && /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(v);
        if ((action!=="jobs" && !uuid(target)) ||
            (action==="reprint" && (!uuid(requestId) || typeof reason!=="string" ||
              reason.trim().length<8 || reason.length>240 || /[\x00-\x1f]/.test(reason))))
          throw new ApiProblem("INVALID_COMMAND","Invalid print request",400);
        const {rows:[printed]}=await client.query("SELECT public.lab_print($1,$2,$3,$4,$5,$6,$7,$8) AS result",
          [site,req.staff!.host,actor,req.staff!.sessionVersion,action,action==="jobs"?null:target,
           action==="reprint" || (action==="stop" && uuid(requestId))?requestId:null,action==="reprint"?reason:null]);
        if (!printed.result) throw new ApiProblem("PRINT_CONFLICT","Check existing job",409);
        if(!await this.db.ready(client))throw new ApiProblem("UNAVAILABLE","Register not ready",503);
        return printed.result;
      }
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
