import { Inject, Injectable, OnModuleDestroy } from "@nestjs/common";
import { Pool, PoolClient, QueryResultRow } from "pg";
import { APP_CONFIG, AppConfig } from "./config";

@Injectable()
export class DatabaseService implements OnModuleDestroy {
  private readonly pool: Pool;

  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig) {
    this.pool = new Pool({
      connectionString: config.databaseUrl,
      max: 10,
      connectionTimeoutMillis: 5000,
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

  async ready(client?: PoolClient): Promise<boolean> {
    const intent = "(text,text,text,integer,text,timestamptz,text,text,text,text,text,integer,text,text)";
    const sale = "(text,text,text,text,text,jsonb,text,integer,timestamptz)";
    const required = [
      "public.worker_claim_events(text,integer)",
      "public.worker_complete_event(uuid,text)",
      "public.worker_fail_event(uuid,text,text)",
      "public.api_cash_intent" + intent,
      "public.api_paid_review(text,text,text,integer,text,timestamptz,text)",
      "public.api_create_sale_scoped(text,text,text,integer,text,text,text,text,text,jsonb,text,integer,timestamptz)",
    ];
    const forbidden = ["public.cash_intent_v6" + intent, "public.api_create_sale" + sale,
      "public.create_sale_v6" + sale];
    try {
      const { rows: [row] } = await (client ?? this.pool).query<{ ready: boolean }>(`
        SELECT current_user = 'taukei_app'
          AND NOT has_table_privilege('public.payments', 'INSERT,UPDATE,DELETE,TRUNCATE')
          AND NOT has_sequence_privilege('public.receipt_number_seq','USAGE,UPDATE')
          AND NOT has_sequence_privilege('public.order_number_seq','USAGE,UPDATE')
          AND EXISTS (SELECT FROM pg_trigger WHERE tgrelid='public.checkout_requests'::regclass
            AND tgname='cash_intent_guard' AND tgenabled IN ('O','A')
            AND tgfoid='public.enforce_cash_intent()'::regprocedure AND tgtype=7)
          AND (to_regprocedure('public.require_register_quote()') IS NULL OR
            (SELECT count(*)=3 FROM pg_trigger WHERE tgfoid=to_regprocedure('public.require_register_quote()')
              AND tgenabled IN ('O','A') AND tgtype=7 AND tgqual IS NULL AND (tgrelid,tgname) IN
                (('public.checkouts'::regclass,'register_checkout'),('public.cash_intents'::regclass,'register_quote'),
                 ('public.checkout_requests'::regclass,'register_settlement'))))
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
        [this.config.installationId, this.config.allowedHosts, required, forbidden]);
      return row?.ready === true;
    } catch {
      return false;
    }
  }

  async onModuleDestroy(): Promise<void> {
    await this.pool.end();
  }
}
