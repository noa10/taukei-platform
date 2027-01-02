import { ApiProblem } from "./errors";
import { Inject, Injectable, OnModuleDestroy } from "@nestjs/common";
import { Pool, PoolClient, QueryResultRow } from "pg";
import { APP_CONFIG, staffCatalogEnabled, practiceCashEnabled, practiceKitchenEnabled, practiceKitchenActive, syntheticIntegratedEnabled, openingEvidenceEnabled, strictCatalogEnabled, strictCatalogActive, strictCatalogCashEnabled, strictCatalogCashActive, strictCatalogPrepareEnabled, strictCatalogPrepareActive, strictCatalogSettlementEnabled, strictCatalogSettlementActive, strictCatalogPostingEnabled, strictCatalogPostingActive, strictCatalogDrawerReadEnabled, strictCatalogDrawerReadActive, strictCatalogDrawerCountEnabled, strictCatalogDrawerCountActive, strictCatalogDrawerWitnessEnabled, strictCatalogDrawerWitnessActive, AppConfig } from "./config";

@Injectable()
export class DatabaseService implements OnModuleDestroy {
  private readonly pool: Pool;

  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig) {
    this.pool = new Pool({
      connectionString: config.databaseUrl,
      max: 10,
      connectionTimeoutMillis: 2500,
      idleTimeoutMillis: 30000,
      application_name: `taukei-api-${config.installationId}`,
    });
    this.pool.on("error", (error) => {
      console.error(`PostgreSQL pool error: ${error.message}`);
    });
  }

  async query<T extends QueryResultRow>(
    text: string,
    values: readonly unknown[] = [],
  ): Promise<T[]> {
    const result = await this.pool.query<T>(text, [...values]);
    return result.rows;
  }

  async transaction<T>(work: (client: PoolClient) => Promise<T>): Promise<T> {
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      const result = await work(client);
      await client.query("COMMIT");
      return result;
    } catch (error) {
      await client.query("ROLLBACK").catch(() => undefined);
      throw error;
    } finally {
      client.release();
    }
  }

  async guardedQuery<T extends QueryResultRow>(text: string, values: readonly unknown[]): Promise<T[]> {
    return this.transaction(async client => {
      // C01 must observe the fresh post-lock statement snapshot, even when
      // the surrounding connection defaults to REPEATABLE READ.
      if (strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled) await client.query("SET TRANSACTION ISOLATION LEVEL READ COMMITTED");
      const guard = async () => {
        if (!await this.ready(client)) throw new ApiProblem("DATABASE_UNAVAILABLE","Register not ready",503);
      };
      await guard();
      const result = await client.query<T>(text, [...values]);
      await guard();
      return result.rows;
    });
  }

  async checkedQuery<T extends QueryResultRow>(text:string, values:unknown[], beforeWrite?:()=>void):Promise<T[]> {
    return this.transaction(async client => {
      await client.query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ");
      if (!await this.ready(client)) throw new Error("Worker database not ready");
      beforeWrite?.();
      return (await client.query<T>(text, values)).rows;
    });
  }

  async ready(client?: PoolClient): Promise<boolean> {
    if (practiceKitchenEnabled ? !practiceKitchenActive() : process.env.TAUKEI_PRACTICE_KITCHEN !== undefined) return false;
    if (strictCatalogEnabled ? !strictCatalogActive() : process.env.TAUKEI_STRICT_CATALOG !== undefined) return false;
    if (strictCatalogCashEnabled ? !strictCatalogCashActive() : process.env.TAUKEI_STRICT_CATALOG_CASH !== undefined) return false;
    if (strictCatalogPrepareEnabled ? !strictCatalogPrepareActive() : process.env.TAUKEI_STRICT_CATALOG_PREPARE !== undefined) return false;
    if (strictCatalogSettlementEnabled ? !strictCatalogSettlementActive() : process.env.TAUKEI_STRICT_CATALOG_SETTLEMENT !== undefined) return false;
    if (strictCatalogPostingEnabled ? !strictCatalogPostingActive() : process.env.TAUKEI_STRICT_CATALOG_POSTING !== undefined) return false;
    if (strictCatalogDrawerReadEnabled ? !strictCatalogDrawerReadActive() : process.env.TAUKEI_STRICT_CATALOG_DRAWER_READ !== undefined) return false;
    if (strictCatalogDrawerCountEnabled ? !strictCatalogDrawerCountActive() : process.env.TAUKEI_STRICT_CATALOG_DRAWER_COUNT !== undefined) return false;
    if (strictCatalogDrawerWitnessEnabled ? !strictCatalogDrawerWitnessActive() : process.env.TAUKEI_STRICT_CATALOG_DRAWER_WITNESS !== undefined) return false;
    const intent = "(text,text,text,integer,text,timestamptz,text,text,text,text,text,integer,text,text)";
    const sale = "(text,text,text,text,text,jsonb,text,integer,timestamptz)";
    const strict = process.env.TAUKEI_STRICT === "required";
    const drawer = "public.api_drawer(text,text,text,integer,text,timestamptz,text,text,uuid,integer,text,text)";
    const catalog = staffCatalogEnabled;
    const practice = practiceCashEnabled;
    const syntheticClose = syntheticIntegratedEnabled && process.env.TAUKEI_SYNTHETIC_SHIFT_CLOSE === "enabled";
    // Exactly four supported practice fixtures. Never accept a permissive set:
    // the flag combination selects the one digest derived from reviewed SQL.
    const practiceDigest = syntheticIntegratedEnabled
      ? (openingEvidenceEnabled
        ? "2533ee1b58b381e0fb940a2dd6e28b966be7243713451abbd629e1f6c629598c"
        : "1fd0e5c579993edb6b73693edd0fba3e4d70f21035bbaa22ae86584b91b88cec")
      : (openingEvidenceEnabled
        ? "33b9b4dd97e7abb5390f4b77401da45a8339b001f7241551ed27d5cb8776dd9f"
        : "4ba01e34ee01ad5987ee33189b570ca6a4d19401e29157857e804b48fa49f46a");
    const baselineRequired = [
      ...(syntheticIntegratedEnabled ? ["public.synthetic_site_ready()"] : []),
      ...(syntheticClose ? ["public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)"] : []),
      ...(practice ? ["public.practice_cash(text,text,text,integer,text,text,jsonb)"] : []),
      ...(catalog ? ["public.station_command(text,text,text,integer,text,text,jsonb)"] : []),
      "public.api_installation_ready(text,text[])",
      ...(process.env.TAUKEI_TABLE_LAB==="synthetic" ? ["public.lab_print(text,text,text,integer,text,uuid,uuid,text)", "public.lab_open(text,text,text,integer,text)", "public.lab_store(text,text,integer,text,jsonb,text,jsonb)"] : []),
      ...(strict ? [drawer] : []),
      "public.api_authorize_bearer(text,text,text,integer,timestamptz)",
      "public.api_create_web_session(text,text,text,integer,text,timestamptz,timestamptz)",
      "public.api_resolve_web_session(text,text,text,timestamptz)",
      "public.api_revoke_web_session(text,text,text,timestamptz)",
      "public.api_get_checkout_scoped(text,text,text,text,integer,text,timestamptz)",
      "public.api_export_sales(text,text,text,integer,text,timestamptz)",
      "public.api_cash_shift(text,text,text,integer,text,timestamptz,text)",
      "public.api_confirm_cash(text,text,text,integer,text,timestamptz,text,text,text)",
      "public.api_kitchen_tickets(text,text,text,integer,text,timestamptz)",
      "public.api_advance_kitchen(text,text,text,integer,text,timestamptz,uuid,integer)",
      "public.worker_claim_events(text,text,integer)",
      "public.worker_complete_event(uuid,text)",
      "public.worker_fail_event(uuid,text,text)",
      "public.api_cash_intent" + intent,
      "public.api_paid_review(text,text,text,integer,text,timestamptz,text)",
      "public.api_create_sale_scoped(text,text,text,integer,text,text,text,text,text,jsonb,text,integer,timestamptz)",
    ];
    // Stage A has no financial, opening, quote, enrollment, worker or legacy
    // mutation surface. Keep the older helper source pins but revoke their
    // runtime EXECUTE in the dedicated fixture.
    const strictBase = ["public.synthetic_site_ready()", "public.api_installation_ready(text,text[])",
      "public.api_authorize_bearer(text,text,text,integer,timestamptz)"];
    const strictCommands = ["public.strict_catalog_ready()",
      "public.strict_catalog_command(text,text,text,integer,text,text,jsonb)"];
    const cashCommands = ["public.strict_cash_ready()",
      "public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const prepareCommands = ["public.strict_prepare_ready()",
      "public.strict_prepare_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const settlementCommands = ["public.strict_settle_ready()",
      "public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const postingCommands = ["public.strict_post_ready()",
      "public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const drawerReadCommands = ["public.strict_drawer_read_ready()",
      "public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const drawerCountCommands = ["public.strict_drawer_count_ready()",
      "public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const drawerWitnessCommands = ["public.strict_drawer_witness_ready()",
      "public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb)"];
    const required = strictCatalogDrawerWitnessEnabled ? [...strictBase, ...drawerWitnessCommands] : strictCatalogDrawerCountEnabled ? [...strictBase, ...drawerCountCommands] : strictCatalogDrawerReadEnabled ? [...strictBase, ...drawerReadCommands] : strictCatalogPostingEnabled ? [...strictBase, ...postingCommands] : strictCatalogSettlementEnabled ? [...strictBase, ...settlementCommands] : strictCatalogPrepareEnabled ? [...strictBase, ...prepareCommands] : strictCatalogCashEnabled ? [...strictBase, ...cashCommands] :
      strictCatalogEnabled ? [...strictBase, ...strictCommands] : baselineRequired;
    const forbidden = ["public.worker_claim_events(text,integer)", "public.admin_bind_installation(text,text,text,text)", "public.api_retire_idempotency_key(text)", "public.api_get_checkout(text,text)", "public.cash_intent_v6" + intent, "public.api_create_sale" + sale,
      "public.create_sale_v6" + sale,
      ...(strictCatalogEnabled ? baselineRequired.filter(signature => !strictBase.includes(signature)) : []),
      ...(strictCatalogCashEnabled ? strictCommands : []),
      ...(strictCatalogPrepareEnabled || strictCatalogSettlementEnabled || strictCatalogPostingEnabled || strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? cashCommands : []),
      ...(strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? postingCommands : []),
      ...(strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? drawerReadCommands : []),
      ...(strictCatalogDrawerWitnessEnabled ? drawerCountCommands : [])];
    try {
      const { rows: [row] } = await (client ?? this.pool).query<{ ready: boolean }>(`
        SELECT current_user = 'taukei_app'
          ${strictCatalogEnabled ? `
          AND to_regnamespace('strict_catalog') IS NOT NULL
          -- Pin the attestation helper itself, the runtime read dispatcher,
          -- and the private catalog/immutability helpers independently.
          AND CASE WHEN NOT EXISTS (
            SELECT FROM (VALUES
              ('public','strict_catalog_ready','','text[]',true,${!strictCatalogCashEnabled},'s','sql','search_path=pg_catalog, public, strict_catalog, pg_temp','fa8ff960c9799962df7d17ef177c7e0067e8119a0229f7b4946e4849d00bf719'),
              ('public','strict_catalog_command','text, text, text, integer, text, text, jsonb','jsonb',true,${!strictCatalogCashEnabled},'v','plpgsql','search_path=pg_catalog, public, strict_catalog, pg_temp','af6d57746f177dd471c0b688c8bd78e9feba9417f92f5144b205dbd0e2c66e89'),
              ('strict_catalog','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_catalog, pg_temp','12cb408ea840859ec16f95e2aac9ad96ff8fc60973b8c0d7d2b9c081ddf6d342'),
              ('strict_catalog','freeze_mapping','','trigger',false,false,'v','plpgsql','search_path=pg_catalog','b19bcea04d6e8919a840f211a93271d622e52963fcc81df76e648089350bb2d7')
              ${strictCatalogCashEnabled ? `
              ,('public','strict_cash_ready','','text[]',true,${!strictCatalogPrepareEnabled && !strictCatalogSettlementEnabled && !strictCatalogPostingEnabled && !strictCatalogDrawerReadEnabled && !strictCatalogDrawerCountEnabled && !strictCatalogDrawerWitnessEnabled},'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, pg_temp','adfe7aa453df22283ac4a4ba43df04651e7bf1f272bd41db86798c4cfc568195')
              ,('public','strict_cash_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,${!strictCatalogPrepareEnabled && !strictCatalogSettlementEnabled && !strictCatalogPostingEnabled && !strictCatalogDrawerReadEnabled && !strictCatalogDrawerCountEnabled && !strictCatalogDrawerWitnessEnabled},'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, pg_temp','1034272d55a391d7e6e771b9db09b9ff2cff5c7169d4cc0e4f2d13d6011092b4')
              ,('strict_cash','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, pg_temp','2cfb6ebed22f5fe58b90d31ea3ce7327e73f61247477c15613f94caf31428bae')
              ` : ""}
              ${strictCatalogPrepareEnabled ? `
              ,('public','strict_prepare_ready','','text[]',true,true,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_prepare, pg_temp','9b2d8a428b08e6618e8f209ac25caf3e58851551e1b1a71e67374e4c80d56ed8')
              ,('public','strict_prepare_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,true,'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_prepare, pg_temp','244249dabd6c41422b7f83d13be5684fa88e5c7bdc46bcf8ad61c419285f529e')
              ,('strict_prepare','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_prepare, pg_temp','55bc44c33965688f408622c37258ebf30f43a6ea283d353cd67dcf24b67c0520')
              ` : ""}
              ${strictCatalogSettlementEnabled ? `
              ,('public','strict_settle_ready','','text[]',true,true,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_settle, pg_temp','899833f50481efc68846eb89e2e9cec138ae9a811ad8985656065043eb6082b9')
              ,('public','strict_settle_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,true,'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_settle, pg_temp','c9974f29acedad2a6cda9dafd233b4add4d6be513a7f69f4d6a8b9422e26f074')
              ,('strict_settle','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_settle, pg_temp','b897826e0a5fe57e292860c4548120a86496e4081a1d0a6235c339e5b3417741')
              ` : ""}
              ${strictCatalogPostingEnabled || strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? `
              ,('public','strict_post_ready','','text[]',true,${strictCatalogPostingEnabled},'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, pg_temp','ea8fde9f54c33f406b40eb21ff0f60fbe93a1cc115c9c8fe6694a8e2091ed7f7')
              ,('public','strict_post_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,${strictCatalogPostingEnabled},'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, pg_temp','edda80dbdc89499451e75f2797d632c6d2486782024c678c2e8072e10ce1a22b')
              ,('strict_post','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_post, pg_temp','5ad9d44f9c21fb29afc0aa23f854d1c88bd80a25f12c00cefb70f12cd109a793')
              ` : ""}
              ${strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? `
              ,('public','strict_drawer_read_ready','','text[]',true,${strictCatalogDrawerReadEnabled},'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, pg_temp','4f71ed48efebceb8ea78ea1bc9cbba540779e67d493fbe5126cad48be9984ee4')
              ,('public','strict_drawer_read_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,${strictCatalogDrawerReadEnabled},'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, pg_temp','e5e04134d7a44e13c18b094f83b707fad8d85b81b12d928b38a3dec16991d685')
              ,('strict_drawer_read','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_drawer_read, pg_temp','4c4ff520a6b0bd420bb567f9a87610385692711ca8e7f015f5abcdd8e6c4fcce')
              ` : ""}
              ${strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? `
              ,('public','strict_drawer_count_ready','','text[]',true,${strictCatalogDrawerCountEnabled},'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, pg_temp','165394d0a4bcc3c3eef43d928fa87a7afd1ef0c5aa0ab1d22494fe121a38c2e7')
              ,('public','strict_drawer_count_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,${strictCatalogDrawerCountEnabled},'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, pg_temp','50654565fd227aabc6da317980d506afb5ecb9dc75ac4d1aa49e8b66a07ad0ac')
              ,('strict_drawer_count','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_drawer_count, pg_temp','3d38daf7a9e90cafebf9b19cab9c37837c62177015ce3f59245f371710ad052d')
              ` : ""}
              ${strictCatalogDrawerWitnessEnabled ? `
              ,('public','strict_drawer_witness_ready','','text[]',true,true,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, strict_drawer_witness, pg_temp','ce530127ee523d6c67a8db27595c074dbe0ca0d4efd1b0ec5747e78fa35ecd7f')
              ,('public','strict_drawer_witness_command','text, text, text, integer, text, bigint, text, jsonb','jsonb',true,true,'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, strict_drawer_witness, pg_temp','ebbd5906ea84e76d779aa79d4388e3f76845c5644a726adcc306819b76659789')
              ,('strict_drawer_witness','contract_digest','','text',false,false,'s','sql','search_path=pg_catalog, public, strict_drawer_witness, pg_temp','5238a42059bbfeca18a7ce87151821a859d525a8023f5ff13f671884d4d4af05')
              ` : ""}
            ) expected(namespace,name,argtypes,return_type,definer,granted,volatility,language,path,digest)
            WHERE NOT EXISTS (SELECT FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
              JOIN pg_language l ON l.oid=p.prolang
              WHERE n.nspname=expected.namespace AND p.proname=expected.name
                AND oidvectortypes(p.proargtypes)=expected.argtypes AND p.prorettype=expected.return_type::regtype
                AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
                AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.payments'::regclass)
                AND p.prosecdef=expected.definer AND p.provolatile::text=expected.volatility
                AND l.lanname=expected.language AND p.proconfig=
                  CASE WHEN expected.namespace IN ('strict_post','strict_drawer_read','strict_drawer_count','strict_drawer_witness') OR (expected.namespace='public' AND
                    expected.name IN ('strict_post_ready','strict_post_command','strict_drawer_read_ready','strict_drawer_read_command','strict_drawer_count_ready','strict_drawer_count_command','strict_drawer_witness_ready','strict_drawer_witness_command'))
                    THEN ARRAY[expected.path,'TimeZone=UTC','DateStyle=ISO, YMD']
                    ELSE ARRAY[expected.path] END
                AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')=expected.digest
                AND has_function_privilege(p.oid,'EXECUTE')=expected.granted)
          ) THEN ${strictCatalogDrawerWitnessEnabled ? 'public.strict_drawer_witness_ready()' : strictCatalogDrawerCountEnabled ? 'public.strict_drawer_count_ready()' : strictCatalogDrawerReadEnabled ? 'public.strict_drawer_read_ready()' : strictCatalogPostingEnabled ? 'public.strict_post_ready()' : strictCatalogSettlementEnabled ? 'public.strict_settle_ready()' : strictCatalogPrepareEnabled ? 'public.strict_prepare_ready()' : strictCatalogCashEnabled ? 'public.strict_cash_ready()' : 'public.strict_catalog_ready()'} = $7::text[] ELSE false END
          ` : `
          AND to_regnamespace('strict_catalog') IS NULL
          AND to_regprocedure('public.strict_catalog_ready()') IS NULL
          AND to_regprocedure('public.strict_catalog_command(text,text,text,integer,text,text,jsonb)') IS NULL
          `}
          ${strictCatalogCashEnabled ? `
          AND to_regnamespace('strict_cash') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_cash') IS NULL
          AND to_regprocedure('public.strict_cash_ready()') IS NULL
          AND to_regprocedure('public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${strictCatalogPrepareEnabled ? `
          AND to_regnamespace('strict_prepare') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_prepare') IS NULL
          AND to_regprocedure('public.strict_prepare_ready()') IS NULL
          AND to_regprocedure('public.strict_prepare_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${strictCatalogSettlementEnabled ? `
          AND to_regnamespace('strict_settle') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_settle') IS NULL
          AND to_regprocedure('public.strict_settle_ready()') IS NULL
          AND to_regprocedure('public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${strictCatalogPostingEnabled || strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? `
          AND to_regnamespace('strict_post') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_post') IS NULL
          AND to_regprocedure('public.strict_post_ready()') IS NULL
          AND to_regprocedure('public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${strictCatalogDrawerReadEnabled || strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? `
          AND to_regnamespace('strict_drawer_read') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_drawer_read') IS NULL
          AND to_regprocedure('public.strict_drawer_read_ready()') IS NULL
          AND to_regprocedure('public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${strictCatalogDrawerCountEnabled || strictCatalogDrawerWitnessEnabled ? `
          AND to_regnamespace('strict_drawer_count') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_drawer_count') IS NULL
          AND to_regprocedure('public.strict_drawer_count_ready()') IS NULL
          AND to_regprocedure('public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${strictCatalogDrawerWitnessEnabled ? `
          AND to_regnamespace('strict_drawer_witness') IS NOT NULL
          ` : `
          AND to_regnamespace('strict_drawer_witness') IS NULL
          AND to_regprocedure('public.strict_drawer_witness_ready()') IS NULL
          AND to_regprocedure('public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
          `}
          ${syntheticIntegratedEnabled ? `
          AND EXISTS (SELECT FROM pg_proc p WHERE p.oid=to_regprocedure('public.synthetic_site_ready()')
            AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
            AND p.prosecdef AND p.provolatile='s'
            AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='sql')
            AND p.proconfig=ARRAY['search_path=pg_catalog, public']
            AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
              ='05f3fc67a1837ec21ed8c2847091e600d04d0558cd59ecb81b9e39e52df81382')
          AND public.synthetic_site_ready()
          ` : ""}
          ${syntheticClose ? `
          AND NOT EXISTS (
            SELECT FROM (VALUES
              ('public.synthetic_count_immutable()',false,'v','plpgsql','938ea5a12477afa2497f528f2965d85a11cc8f1942b20d1f7fe6cc073cb41bd6'),
              ('public.synthetic_intent_guard()',false,'v','plpgsql','8d7f5c257f3198f504dbeca89c341c46eb08d8a00fd7e9757da7bc8137cc1215'),
              ('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)',true,'v','plpgsql','8e60c7e9191874ce16b528684a5b41e88da6d301686f6f5d47b074e8fc425067')
            ) expected(signature,definer,volatility,language,digest)
            LEFT JOIN pg_proc p ON p.oid=to_regprocedure(expected.signature)
            WHERE p.oid IS NULL OR p.proowner<>(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              OR p.prosecdef<>expected.definer OR p.provolatile::text<>expected.volatility
              OR p.prolang<>(SELECT oid FROM pg_language WHERE lanname=expected.language)
              OR p.proconfig IS DISTINCT FROM ARRAY['search_path=pg_catalog, public']
              OR encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')<>expected.digest
          )
          AND EXISTS (SELECT FROM pg_trigger t WHERE t.tgrelid='public.cash_intents'::regclass
            AND t.tgname='synthetic_intent_guard' AND t.tgenabled IN ('O','A') AND t.tgtype=7
            AND NOT t.tgisinternal AND t.tgqual IS NULL AND t.tgnargs=0
            AND t.tgfoid=to_regprocedure('public.synthetic_intent_guard()'))
          AND EXISTS (SELECT FROM pg_trigger t WHERE t.tgrelid='public.synthetic_shift_counts'::regclass
            AND t.tgname='synthetic_count_immutable' AND t.tgenabled IN ('O','A') AND t.tgtype=27
            AND NOT t.tgisinternal AND t.tgqual IS NULL AND t.tgnargs=0
            AND t.tgfoid=to_regprocedure('public.synthetic_count_immutable()'))
          ` : ""}
          ${process.env.TAUKEI_TABLE_LAB==="synthetic" ? `
          AND (SELECT count(*) FROM pg_class WHERE relnamespace='table_lab'::regnamespace
            AND relname IN ('proposals','count_basis','retired_proposals') AND relkind='r'
            AND NOT has_table_privilege(current_user,oid,'INSERT,UPDATE,DELETE,TRUNCATE'))=3
          AND NOT EXISTS (SELECT FROM pg_proc WHERE pronamespace='table_lab'::regnamespace
            AND proname IN ('api_drawer','drawer_v16','basis','capture_count')
            AND has_function_privilege(current_user,oid,'EXECUTE'))
          AND NOT EXISTS (
            SELECT FROM (VALUES
              ('public.receipts','enqueue_counter','enqueue',5),
              ('table_lab.allocations','enqueue_table','enqueue',5),
              ('public.receipts','post_counter','post_payment',5),
              ('table_lab.payments','post_table','post_payment',5),
              ('table_lab.payments','bind_shift','bind_shift',7),
              ('table_lab.service','no_service_on_hold','guard_hold',19),
              ('table_lab.payments','no_table_on_hold','guard_hold',7),
              ('public.payments','no_sale_on_hold','guard_hold',7),
              ('public.cash_intents','no_intent_on_hold','guard_hold',7),
              ('table_lab.count_basis','count_basis_immutable','immutable_audit_row',27),
              ('table_lab.retired_proposals','retired_proposals_immutable','immutable_audit_row',27),
              ('public.drawer_events','capture_count','capture_count',5),
              ('public.drawer_events','serialize_count','guard_hold',7),
              ('public.shifts','no_shift_on_hold','guard_hold',23),
              ('public.installations','fixed_site','fixed_site',31)
            ) required(rel,name,fn,kind)
            WHERE NOT EXISTS (
              SELECT FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
              JOIN pg_namespace n ON n.oid=c.relnamespace
              JOIN pg_proc p ON p.oid=t.tgfoid
              JOIN pg_namespace f ON f.oid=p.pronamespace
              WHERE n.nspname||'.'||c.relname=required.rel AND t.tgname=required.name
                AND f.nspname='table_lab' AND p.proname=required.fn AND t.tgtype=required.kind
                AND t.tgenabled IN ('O','A') AND NOT t.tgisinternal
                AND t.tgqual IS NULL
                AND ARRAY(SELECT a.attname::text FROM unnest(t.tgattr) k(num)
                  JOIN pg_attribute a ON a.attrelid=t.tgrelid AND a.attnum=k.num
                  ORDER BY a.attname) = CASE required.name
                    WHEN 'no_shift_on_hold' THEN ARRAY['closed_at']
                    WHEN 'fixed_site' THEN ARRAY['installation_id','merchant_id','outlet_id']
                    ELSE ARRAY[]::text[] END
            )
          )` : ""}
          AND EXISTS (SELECT FROM pg_trigger t
            WHERE t.tgrelid='public.orders'::regclass AND t.tgname='route_ticket'
              AND t.tgfoid=to_regprocedure('public.taukei_route_ticket()')
              AND t.tgtype=5 AND t.tgenabled IN ('O','A') AND NOT t.tgisinternal
              AND t.tgqual IS NULL)
          AND EXISTS (SELECT FROM pg_trigger t
            WHERE t.tgrelid='public.outbox_events'::regclass AND t.tgname='publish_ticket'
              AND t.tgfoid=to_regprocedure('public.taukei_publish_ticket()')
              AND t.tgtype=17 AND t.tgenabled IN ('O','A') AND NOT t.tgisinternal
              AND t.tgqual IS NOT NULL
              AND t.tgnargs=0
              AND pg_get_triggerdef(t.oid) =
                'CREATE TRIGGER publish_ticket AFTER UPDATE OF status ON public.outbox_events FOR EACH ROW WHEN ((new.status = ''published''::text)) EXECUTE FUNCTION taukei_publish_ticket()'
              -- Pin LF-normalized bodies from 0004, 0014 and synthetic 0017/0018.
              AND NOT EXISTS (
                SELECT FROM (VALUES
                  ${process.env.TAUKEI_TABLE_LAB==="synthetic" ? `
                  ((SELECT oid::regprocedure FROM pg_proc WHERE pronamespace='table_lab'::regnamespace
                    AND proname='capture_count' AND pronargs=0), false, 'search_path=pg_catalog, public',
                   '5c362f6eb816d8dfb7e58be7cc59385b724e1fbcf87e699d35d2c20dfce16dce'),
                  ((SELECT oid::regprocedure FROM pg_proc WHERE pronamespace='table_lab'::regnamespace
                    AND proname='immutable_audit_row' AND pronargs=0), false, 'search_path=pg_catalog',
                   'c1b552aa128b878944b5ecd1ff0ed6a47ff72482a41847eda2be7d91b38c9e4e'),
                  ` : ""}
                  (to_regprocedure('public.guard_event_destination()'), false, 'search_path=pg_catalog, public',
                   'a46a159f222c72787d790494f0176cee317a1c7c46d154f3fe8729a906deb40d'),
                  (to_regprocedure('public.taukei_publish_ticket()'), true, 'search_path=pg_catalog, public, pg_temp',
                   'd8b9d89fc35acfc65a25e7867d2f98a7aa4508b8488ffccc7caa59d49b5aa2e9'),
                  (to_regprocedure('public.taukei_route_ticket()'), true, 'search_path=pg_catalog, public',
                   '3ea8a66971d4fcac8f2e06c33af2e99a706a314fe5ba2d1c22000df5c71ff026'),
                  (to_regprocedure('public.taukei_project_ticket(public.outbox_events)'), true, 'search_path=pg_catalog, public, pg_temp',
                   'a98ed24845bedc00293146b72297a2131a28f9a8b97f3a5ce1e90f83b56e4a59')
                ) expected(id,definer,path,digest)
                LEFT JOIN pg_proc p ON p.oid=expected.id
                WHERE p.oid IS NULL OR p.prosecdef<>expected.definer
                  OR p.proowner<>(SELECT relowner FROM pg_class WHERE oid=t.tgrelid)
                  OR has_function_privilege(current_user,p.oid,'EXECUTE')
                  OR p.provolatile <> 'v'
                  OR p.prolang<>(SELECT oid FROM pg_language WHERE lanname='plpgsql')
                  OR p.proconfig IS DISTINCT FROM ARRAY[expected.path]
                  OR encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')<>expected.digest)
              AND ARRAY(SELECT a.attname::text FROM unnest(t.tgattr) k(num)
                JOIN pg_attribute a ON a.attrelid=t.tgrelid AND a.attnum=k.num
                ORDER BY a.attname)=ARRAY['status'])
          AND EXISTS (SELECT FROM pg_trigger t
            WHERE t.tgrelid='public.outbox_events'::regclass AND t.tgname='event_destination'
              AND t.tgfoid=to_regprocedure('public.guard_event_destination()')
              AND t.tgtype=19 AND t.tgenabled IN ('O','A') AND NOT t.tgisinternal
              AND t.tgqual IS NULL
              AND ARRAY(SELECT a.attname::text FROM unnest(t.tgattr) k(num)
                JOIN pg_attribute a ON a.attrelid=t.tgrelid AND a.attnum=k.num
                ORDER BY a.attname)=ARRAY['status'])
          AND NOT EXISTS (SELECT FROM pg_roles WHERE rolname=current_user AND
            (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls))
          AND NOT EXISTS (SELECT FROM pg_auth_members WHERE member=current_user::regrole)
          AND NOT EXISTS (SELECT FROM pg_proc WHERE pronamespace NOT IN ('pg_catalog'::regnamespace,'information_schema'::regnamespace)
            AND (proowner=current_user::regrole OR (prosecdef AND has_function_privilege(oid,'EXECUTE')
              AND NOT oid = ANY(ARRAY(SELECT to_regprocedure(sig)::oid FROM unnest($3::text[]) f(sig))))))
          AND NOT has_table_privilege('public.payments', 'INSERT,UPDATE,DELETE,TRUNCATE')
          AND NOT has_sequence_privilege('public.receipt_number_seq','USAGE,UPDATE')
          AND NOT has_sequence_privilege('public.order_number_seq','USAGE,UPDATE')
          AND EXISTS (SELECT FROM pg_trigger WHERE tgrelid='public.checkout_requests'::regclass
            AND tgname='cash_intent_guard' AND tgenabled IN ('O','A')
            AND tgfoid='public.enforce_cash_intent()'::regprocedure AND tgtype=7 AND tgqual IS NULL)
          AND NOT EXISTS (SELECT FROM pg_class c WHERE c.relnamespace NOT IN ('pg_catalog'::regnamespace,'information_schema'::regnamespace) AND c.relnamespace::regnamespace::text !~ '^pg_'
            AND c.relkind IN ('r','p','v','m','f') AND (has_table_privilege(c.oid,'INSERT,UPDATE,DELETE,TRUNCATE')
              OR has_any_column_privilege(c.oid,'INSERT,UPDATE')
              OR (has_any_column_privilege(c.oid,'SELECT') AND NOT (
                c.relnamespace='public'::regnamespace AND c.relname IN ('menu_items','modifiers','product_modifiers')))))
          AND
            EXISTS (SELECT FROM pg_trigger WHERE tgrelid='public.outlet_memberships'::regclass
              AND tgname='membership_rotation' AND tgenabled IN ('O','A') AND tgtype=25 AND tgqual IS NULL
              AND tgfoid=to_regprocedure('public.revoke_membership_sessions()')) AND
            EXISTS (SELECT FROM pg_trigger WHERE tgrelid='public.staff'::regclass
              AND tgname='staff_rotation' AND tgenabled IN ('O','A') AND tgtype=19 AND tgqual IS NULL
              AND tgfoid=to_regprocedure('public.advance_staff_version()')) AND
            (NOT $5::boolean OR (to_regprocedure('public.require_register_quote()') IS NOT NULL AND
            EXISTS (SELECT FROM pg_trigger WHERE tgrelid='public.cash_intents'::regclass
              AND tgname='drawer_open' AND tgenabled IN ('O','A') AND tgtype=7 AND tgqual IS NULL
              AND tgfoid=to_regprocedure('public.guard_drawer_intent()'))))
          AND (to_regprocedure('public.require_register_quote()') IS NULL OR
            (SELECT count(*)=3 FROM pg_trigger WHERE tgfoid=to_regprocedure('public.require_register_quote()')
              AND tgenabled IN ('O','A') AND tgtype=7 AND tgqual IS NULL AND (tgrelid,tgname) IN
                (('public.checkouts'::regclass,'register_checkout'),('public.cash_intents'::regclass,'register_quote'),
                 ('public.checkout_requests'::regclass,'register_settlement'))))
          AND NOT EXISTS (SELECT FROM pg_namespace n WHERE n.nspname='table_lab'
            AND has_schema_privilege(n.oid,'USAGE,CREATE'))
          AND NOT has_schema_privilege('public','CREATE')
          AND NOT has_database_privilege(current_database(),'TEMP,CREATE')
          AND EXISTS (SELECT FROM pg_trigger WHERE tgrelid='public.cash_intents'::regclass
            AND tgname='bind_authority' AND tgenabled IN ('O','A') AND tgtype=5 AND tgqual IS NULL
            AND tgfoid=to_regprocedure('public.bind_intent_authority()'))
          AND (SELECT count(*)=3 FROM pg_trigger
            WHERE tgfoid=to_regprocedure('public.rotate_scope_staff()') AND tgenabled IN ('O','A')
              AND tgtype=17 AND tgqual IS NULL AND (tgrelid,tgname) IN (
                ('public.installations'::regclass,'site_rotation'),('public.outlets'::regclass,'outlet_rotation'),
                ('public.merchants'::regclass,'merchant_rotation')))
          AND to_regclass('public.one_live_site_per_outlet') IS NOT NULL
          -- Strict mode requires the 0020 archive-conflict wrapper even when
          -- the previous migration exposes exactly the same callable signature.
          AND (NOT $5 OR EXISTS (
            SELECT FROM pg_proc p WHERE p.oid=to_regprocedure($6::text)
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid=to_regclass('public.drawer_events'))
              -- The drawer and its wrapper can change hands together. Require
              -- the installation migration owner independently of both.
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.payments'::regclass)
              AND p.prosecdef AND p.provolatile='v'
              AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='plpgsql')
              AND p.proconfig=ARRAY['search_path=pg_catalog, public']
              AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
                ='3043b6335c38c713dc17deed9473b4a446dcd3efc22d1fd3da86df63e2f2d901'
          ))
          ${practice ? `
          AND EXISTS (
            SELECT FROM pg_proc p WHERE p.oid=to_regprocedure('public.practice_cash(text,text,text,integer,text,text,jsonb)')
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              AND p.prosecdef AND p.proconfig=ARRAY['search_path=pg_catalog, public, pg_temp']
              AND p.provolatile='v' AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='plpgsql')
              AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
                ='${practiceDigest}'
          )` : ""}
          ${openingEvidenceEnabled ? `
          AND to_regclass('public.practice_opening_intents') IS NOT NULL
          AND (SELECT count(*)=12 FROM pg_attribute a
            WHERE a.attrelid='public.practice_opening_intents'::regclass
              AND a.attnum>0 AND NOT a.attisdropped
              AND ((a.attnotnull AND a.attname IN (
                    'site_id','intent_id','outlet_id','staff_id','session_version',
                    'device_fingerprint','decision','canonical_shift','shift_id',
                    'opening_sen','opened_at'))
                OR (NOT a.attnotnull AND a.attname='committed_shift_id')))
          AND (SELECT count(*)=14 FROM pg_constraint c
            WHERE c.conrelid='public.practice_opening_intents'::regclass AND c.convalidated
              AND c.contype<>'n'
              AND (c.conname,c.contype::text,pg_get_constraintdef(c.oid)) IN (
                ('practice_opening_intent_pk','p',$q$PRIMARY KEY (site_id, intent_id)$q$),
                ('practice_opening_canonical_unique','u',$q$UNIQUE (site_id, canonical_shift)$q$),
                ('practice_opening_shift_unique','u',$q$UNIQUE (site_id, shift_id)$q$),
                ('practice_opening_committed_shift_unique','u',$q$UNIQUE (committed_shift_id)$q$),
                ('practice_opening_decision_values','c',$q$CHECK ((decision = ANY (ARRAY['COMMITTED'::text, 'FENCED_NO_OPENING'::text])))$q$),
                ('practice_opening_decision_binding','c',$q$CHECK ((((decision = 'COMMITTED'::text) AND (committed_shift_id IS NOT NULL) AND (committed_shift_id = shift_id)) OR ((decision = 'FENCED_NO_OPENING'::text) AND (committed_shift_id IS NULL))))$q$),
                ('practice_opening_canonical_binding','c',$q$CHECK ((canonical_shift = ((((((site_id || ':canonical-shift:'::text) || outlet_id) || ':'::text) || staff_id) || ':'::text) || lower(shift_id))))$q$),
                ('practice_opening_intents_opening_sen_check','c',$q$CHECK (((opening_sen >= 0) AND (opening_sen <= 99999999)))$q$),
                ('practice_opening_intents_session_version_check','c',$q$CHECK ((session_version > 0))$q$),
                ('practice_opening_intents_site_id_fkey','f',$q$FOREIGN KEY (site_id) REFERENCES installations(installation_id)$q$),
                ('practice_opening_intents_outlet_id_fkey','f',$q$FOREIGN KEY (outlet_id) REFERENCES outlets(id)$q$),
                ('practice_opening_intents_staff_id_fkey','f',$q$FOREIGN KEY (staff_id) REFERENCES staff(id)$q$),
                ('practice_opening_intents_committed_shift_id_fkey','f',$q$FOREIGN KEY (committed_shift_id) REFERENCES shifts(id)$q$),
                ('practice_opening_intents_site_id_device_fingerprint_fkey','f',$q$FOREIGN KEY (site_id, device_fingerprint) REFERENCES station_devices(site_id, fingerprint)$q$)
              ))
          AND EXISTS (
            SELECT FROM pg_index i
            WHERE i.indexrelid=to_regclass('public.practice_one_live_shift_per_cashier')
              AND i.indrelid='public.shifts'::regclass
              AND i.indisunique AND i.indisvalid AND i.indisready AND i.indpred IS NOT NULL
              AND pg_get_indexdef(i.indexrelid)=$q$CREATE UNIQUE INDEX practice_one_live_shift_per_cashier ON public.shifts USING btree (staff_id, outlet_id) WHERE (closed_at IS NULL)$q$
          )
          AND NOT has_table_privilege('public.practice_opening_intents','INSERT,UPDATE,DELETE,TRUNCATE')
          AND EXISTS (
            SELECT FROM pg_trigger t
            WHERE t.tgrelid='public.practice_opening_intents'::regclass
              AND t.tgname='practice_opening_intent_immutable'
              AND t.tgfoid=to_regprocedure('public.practice_opening_intent_immutable()')
              AND t.tgtype=27 AND t.tgenabled IN ('O','A') AND NOT t.tgisinternal
              AND t.tgqual IS NULL
              AND pg_get_triggerdef(t.oid)=$q$CREATE TRIGGER practice_opening_intent_immutable BEFORE DELETE OR UPDATE ON public.practice_opening_intents FOR EACH ROW EXECUTE FUNCTION practice_opening_intent_immutable()$q$
          )
          AND EXISTS (
            SELECT FROM pg_proc p WHERE p.oid=to_regprocedure('public.practice_opening_intent_immutable()')
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              AND NOT p.prosecdef AND NOT has_function_privilege(p.oid,'EXECUTE')
              AND p.proconfig=ARRAY['search_path=pg_catalog']
              AND p.provolatile='v' AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='plpgsql')
              AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
                ='951ccca915d82aa58cd979319b0e5f1dcc734a5cae93dcb5124a5c03d7647c70'
          )` : ""}
          ${catalog ? `
          AND EXISTS (
            SELECT FROM pg_proc p WHERE p.oid=to_regprocedure('public.owner_price(text,text,text,integer,text,text,text,integer,integer)')
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              AND NOT p.prosecdef AND NOT has_function_privilege(p.oid,'EXECUTE') AND p.proconfig=ARRAY['search_path=pg_catalog, public']
              AND p.provolatile='v' AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='plpgsql')
              AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
                ='af5697d9ed2f8fbca843d26262a5d7ebce51bccb5d2415541cba5394d6c4586f'
          )
          AND EXISTS (
            SELECT FROM pg_proc p WHERE p.oid=to_regprocedure('public.staff_catalog(text,text,text,integer)')
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              AND p.prosecdef AND NOT has_function_privilege(p.oid,'EXECUTE')
              AND p.proconfig=ARRAY['search_path=pg_catalog, public']
              AND p.provolatile='v' AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='plpgsql')
              AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
                ='b15d026823ff855784ea6aa3943763196c63dcfad57882eb9a9529660501e528'
          )
          AND EXISTS (
            SELECT FROM pg_proc p WHERE p.oid=to_regprocedure('public.station_command(text,text,text,integer,text,text,jsonb)')
              AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
              AND p.prosecdef AND p.proconfig=ARRAY['search_path=pg_catalog, public']
              AND p.provolatile='v' AND p.prolang=(SELECT oid FROM pg_language WHERE lanname='plpgsql')
              AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')
                ='f2274cda1084433e9b08c94c33ab4fd9c18288ebd47a35cbc8c38249026a2e29'
          )` : ""}
          AND public.api_installation_ready($1, $2)
          AND has_table_privilege('public.menu_items', 'SELECT')
          AND NOT EXISTS (
            SELECT FROM unnest($3::text[]) AS f(signature)
            WHERE has_function_privilege(to_regprocedure(signature), 'EXECUTE') IS NOT TRUE
          )
          AND NOT EXISTS (
            SELECT FROM unnest($4::text[]) AS f(signature)
            WHERE has_function_privilege(to_regprocedure(signature), 'EXECUTE') IS NOT FALSE
          ) AS ready`,
        [this.config.installationId, this.config.allowedHosts, required, forbidden, strict, drawer,
          ...(strictCatalogEnabled ? [process.env.TAUKEI_MTLS_PINS!.split(",").sort()] : [])]);
      return row?.ready === true;
    } catch {
      return false;
    }
  }

  async onModuleDestroy(): Promise<void> {
    await this.pool.end();
  }
}
