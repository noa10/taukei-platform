import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";

// Disposable native fixtures only. Run before authorizing any synthetic sales.
export async function readinessChecks({query,heartbeat,apiPort}, otherPort) {
  const probe = port => fetch(`http://127.0.0.1:${port}/api/v1/health/ready`,
    {signal:AbortSignal.timeout(2500)}).then(r=>r.status);
  // The native base schema deliberately omits the optional drawer migration.
  assert.equal(query("SELECT to_regclass('public.drawer_events') IS NULL"), "t");
  assert.equal(await probe(apiPort), 200, "Base readiness must not require a drawer");
  const publishTrigger = query("SELECT pg_get_triggerdef(oid) FROM pg_trigger WHERE tgrelid='public.outbox_events'::regclass AND tgname='publish_ticket'")
    .replace(/^CREATE TRIGGER/, "CREATE OR REPLACE TRIGGER");
  const publishFunction = query("SELECT pg_get_functiondef('public.taukei_publish_ticket()'::regprocedure)");
  const projectFunction = query("SELECT pg_get_functiondef('public.taukei_project_ticket(public.outbox_events)'::regprocedure)");
  const snapshot = () => query(`
    SELECT pg_get_triggerdef(oid), tgenabled FROM pg_trigger
      WHERE tgrelid='public.outbox_events'::regclass AND tgname='publish_ticket';
    SELECT pg_get_functiondef(oid), proowner, proacl FROM pg_proc
      WHERE pronamespace='public'::regnamespace AND proname IN
      ('taukei_publish_ticket','taukei_project_ticket','taukei_route_ticket','guard_event_destination') ORDER BY oid;
    SELECT to_jsonb(t) FROM (SELECT * FROM outbox_events ORDER BY id) t;
    SELECT to_jsonb(t) FROM (SELECT * FROM kitchen_tickets ORDER BY order_id) t;
    SELECT to_jsonb(t) FROM payments t ORDER BY 1;
    SELECT to_jsonb(t) FROM receipts t ORDER BY 1;
    SELECT last_value,is_called FROM receipt_number_seq;
    SELECT last_value,is_called FROM order_number_seq;`);
  const baseline = snapshot();
  for (const [breakScope,restore] of [
    ["ALTER TABLE installations DISABLE TRIGGER site_rotation","ALTER TABLE installations ENABLE TRIGGER site_rotation"],
    ["CREATE SCHEMA drift; CREATE VIEW drift.people AS SELECT * FROM staff; GRANT USAGE ON SCHEMA drift TO taukei_app; GRANT SELECT ON drift.people TO taukei_app","DROP SCHEMA drift CASCADE"],
    ["ALTER TABLE cash_intents DISABLE TRIGGER bind_authority","ALTER TABLE cash_intents ENABLE TRIGGER bind_authority"],
    ["GRANT SELECT (session_version) ON staff TO taukei_app","REVOKE SELECT (session_version) ON staff FROM taukei_app"],
    ["GRANT TEMP ON DATABASE taukei TO taukei_app","REVOKE TEMP ON DATABASE taukei FROM taukei_app"],
    ["GRANT pg_monitor TO taukei_app","REVOKE pg_monitor FROM taukei_app"],
    ["ALTER TABLE outlet_memberships DISABLE TRIGGER membership_rotation","ALTER TABLE outlet_memberships ENABLE TRIGGER membership_rotation"],
    ["GRANT EXECUTE ON FUNCTION cash_intent_v6 TO taukei_app","REVOKE EXECUTE ON FUNCTION cash_intent_v6 FROM taukei_app"],
    ["ALTER TABLE checkout_requests DISABLE TRIGGER cash_intent_guard","ALTER TABLE checkout_requests ENABLE TRIGGER cash_intent_guard"],
    ["ALTER TABLE orders DISABLE TRIGGER route_ticket","ALTER TABLE orders ENABLE TRIGGER route_ticket"],
    ["GRANT EXECUTE ON FUNCTION public.guard_event_destination() TO taukei_app",
      "REVOKE EXECUTE ON FUNCTION public.guard_event_destination() FROM taukei_app"],
    ["ALTER FUNCTION public.guard_event_destination() OWNER TO pg_monitor",
      "ALTER FUNCTION public.guard_event_destination() OWNER TO postgres"],
    [projectFunction.replace("UPDATE kitchen_tickets SET", "RETURN; UPDATE kitchen_tickets SET"), projectFunction],
    ["ALTER FUNCTION public.taukei_route_ticket() SET search_path=public",
      "ALTER FUNCTION public.taukei_route_ticket() SET search_path=pg_catalog,public"],
    [publishTrigger.replace("'published'", "'failed'"), publishTrigger],
    [publishFunction.replace("PERFORM taukei_project_ticket(NEW);", "NULL;"), publishFunction],
    ["ALTER FUNCTION public.taukei_publish_ticket() SECURITY INVOKER",
      "ALTER FUNCTION public.taukei_publish_ticket() SECURITY DEFINER"],
    ["ALTER TABLE outbox_events DISABLE TRIGGER publish_ticket","ALTER TABLE outbox_events ENABLE TRIGGER publish_ticket"],
    ["ALTER TABLE outbox_events DISABLE TRIGGER event_destination","ALTER TABLE outbox_events ENABLE TRIGGER event_destination"],
  ]) {
    assert.notEqual(breakScope, restore);
    query(breakScope);
    try {
      assert.equal(await probe(apiPort),503);
      assert.equal(await probe(otherPort),200);
      for(let i=0;i<60 && existsSync(heartbeat);i++) await delay(100);
      assert.equal(existsSync(heartbeat),false);
    } finally {
      query(restore);
    }
    assert.equal(snapshot(), baseline);
    assert.equal(await probe(apiPort),200);
    for(let i=0;i<60 && !existsSync(heartbeat);i++) await delay(100);
    assert.ok(existsSync(heartbeat));
  }
  console.log("Readiness isolation, grant drift, guard and worker heartbeat passed",apiPort);
}
