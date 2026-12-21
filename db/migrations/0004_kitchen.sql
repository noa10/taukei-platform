-- An explicit grant is required in addition to the normal installation, host,
-- session and membership checks. No role gets implicit access to all tickets.
CREATE TABLE kitchen_access (
  installation_id text NOT NULL REFERENCES installations,
  merchant_id text NOT NULL,
  outlet_id text NOT NULL,
  staff_id text NOT NULL,
  PRIMARY KEY (installation_id, staff_id),
  FOREIGN KEY (outlet_id, merchant_id) REFERENCES outlets(id, merchant_id),
  FOREIGN KEY (staff_id, outlet_id) REFERENCES outlet_memberships(staff_id, outlet_id)
);

-- One database per installation. Pin the destination at order creation, never
-- at subscription time. Do not guess a destination for ambiguous legacy data.
CREATE TABLE kitchen_tickets (
  order_id uuid PRIMARY KEY REFERENCES orders,
  installation_id text NOT NULL REFERENCES installations,
  merchant_id text NOT NULL,
  outlet_id text NOT NULL,
  revision integer NOT NULL DEFAULT 0 CHECK (revision >= 0),
  event_id uuid UNIQUE REFERENCES outbox_events,
  stage text CHECK (stage IN ('queued', 'preparing', 'ready')),
  event_payload jsonb,
  FOREIGN KEY (outlet_id, merchant_id) REFERENCES outlets(id, merchant_id),
  CHECK ((revision = 0 AND event_id IS NULL AND stage IS NULL AND event_payload IS NULL)
    OR (revision > 0 AND event_id IS NOT NULL AND stage IS NOT NULL AND event_payload IS NOT NULL))
);
CREATE INDEX kitchen_tickets_scope_idx ON kitchen_tickets(installation_id, merchant_id, outlet_id);

CREATE FUNCTION taukei_route_ticket()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  INSERT INTO kitchen_tickets(order_id, installation_id, merchant_id, outlet_id)
  SELECT NEW.id, min(installation_id), NEW.merchant_id, NEW.outlet_id
  FROM installations
  WHERE merchant_id = NEW.merchant_id AND outlet_id = NEW.outlet_id
  HAVING count(*) = 1 AND bool_and(active);
  RETURN NEW;
END;
$$;
CREATE TRIGGER route_ticket AFTER INSERT ON orders
FOR EACH ROW EXECUTE FUNCTION taukei_route_ticket();

INSERT INTO kitchen_tickets(order_id, installation_id, merchant_id, outlet_id)
SELECT o.id, min(i.installation_id), o.merchant_id, o.outlet_id
FROM orders o JOIN installations i USING (merchant_id, outlet_id)
GROUP BY o.id HAVING count(*) = 1 AND bool_and(i.active);

-- Publication, projection and the existing pg_notify commit together.
-- Never consume a notification body as the source of an order or its scope.
CREATE FUNCTION taukei_project_ticket(e outbox_events)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  ticket kitchen_tickets%ROWTYPE;
  next_stage text;
BEGIN
  SELECT * INTO ticket FROM kitchen_tickets WHERE order_id = e.order_id FOR UPDATE;
  IF NOT FOUND OR e.revision < ticket.revision THEN RETURN; END IF;
  IF e.revision = ticket.revision THEN
    IF e.id IS DISTINCT FROM ticket.event_id OR e.payload IS DISTINCT FROM ticket.event_payload THEN
      RAISE EXCEPTION 'TICKET_REVISION_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    RETURN;
  END IF;
  next_stage := CASE e.revision WHEN 1 THEN 'queued' WHEN 2 THEN 'preparing' WHEN 3 THEN 'ready' END;
  IF e.revision <> ticket.revision + 1 OR next_stage IS NULL
    OR e.topic <> 'order.updated' OR e.job_id <> 'order.updated:' || e.order_id::text || ':' || e.revision
    OR NOT (e.payload @> jsonb_build_object(
      'schemaVersion', 1, 'eventId', e.id, 'type', e.topic, 'orderId', e.order_id,
      'saleId', e.sale_id, 'revision', e.revision, 'status', 'paid'))
    OR coalesce(e.payload->>'stage', 'queued') <> next_stage
    OR NOT EXISTS (SELECT FROM orders o WHERE o.id = e.order_id AND o.sale_id = e.sale_id
      AND o.checkout_id = e.payload->>'checkoutId' AND o.merchant_id = ticket.merchant_id
      AND o.outlet_id = ticket.outlet_id) THEN
    RAISE EXCEPTION 'TICKET_EVENT_MISMATCH' USING ERRCODE = 'P0001';
  END IF;
  UPDATE kitchen_tickets SET revision=e.revision, event_id=e.id, stage=next_stage, event_payload=e.payload
  WHERE order_id=e.order_id;
END;
$$;

CREATE FUNCTION taukei_publish_ticket()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM taukei_project_ticket(NEW);
  RETURN NEW;
END;
$$;
CREATE TRIGGER publish_ticket AFTER UPDATE OF status ON outbox_events
FOR EACH ROW WHEN (NEW.status = 'published') EXECUTE FUNCTION taukei_publish_ticket();

DO $$
DECLARE e outbox_events%ROWTYPE;
BEGIN
  FOR e IN SELECT * FROM outbox_events WHERE status='published' ORDER BY order_id, revision LOOP
    PERFORM taukei_project_ticket(e);
  END LOOP;
END;
$$;

CREATE FUNCTION taukei_kitchen_scope(
  p_installation text, p_host text, p_staff text, p_version integer, p_hash text, p_now timestamptz
) RETURNS kitchen_access LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  context jsonb;
  scope kitchen_access%ROWTYPE;
BEGIN
  context := taukei_auth_context(p_installation, p_host, p_staff, p_version, p_hash, p_now);
  SELECT * INTO scope FROM kitchen_access
    WHERE installation_id=p_installation AND staff_id=p_staff
      AND merchant_id=context->>'merchantId' AND outlet_id=context->>'outletId' FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ROLE_FORBIDDEN' USING ERRCODE='P0001'; END IF;
  RETURN scope;
END;
$$;

CREATE FUNCTION api_kitchen_tickets(
  p_installation text, p_host text, p_staff text, p_version integer, p_hash text, p_now timestamptz
) RETURNS SETOF jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE scope kitchen_access%ROWTYPE;
BEGIN
  scope := taukei_kitchen_scope(p_installation, p_host, p_staff, p_version, p_hash, p_now);
  RETURN QUERY SELECT jsonb_build_object(
    'schemaVersion', 1, 'type', 'order.updated', 'eventId', t.event_id,
    'orderId', t.order_id, 'revision', t.revision, 'orderNumber', o.order_number::text,
    'stage', t.stage, 'createdAt', to_char(o.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
    'items', (SELECT jsonb_agg(jsonb_build_object(
        'name', item.product_name, 'quantity', item.quantity,
        'modifiers', ARRAY(SELECT m->>'name' FROM jsonb_array_elements(item.modifiers) m)
      ) ORDER BY item.line_number) FROM order_items item WHERE item.order_id=t.order_id)
  )
  FROM kitchen_tickets t JOIN orders o ON o.id=t.order_id
  WHERE t.installation_id=scope.installation_id AND t.merchant_id=scope.merchant_id
    AND t.outlet_id=scope.outlet_id AND t.revision>0
  ORDER BY o.order_number;
END;
$$;

-- Only explicit cook actions can enqueue the next stage. A replay, refresh
-- or delayed command from another screen never advances an order twice.
CREATE FUNCTION api_advance_kitchen(
  p_installation text, p_host text, p_staff text, p_version integer, p_hash text, p_now timestamptz,
  p_order uuid, p_revision integer
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  scope kitchen_access%ROWTYPE;
  ticket kitchen_tickets%ROWTYPE;
  event_id uuid := gen_random_uuid();
  next_stage text;
BEGIN
  scope := taukei_kitchen_scope(p_installation, p_host, p_staff, p_version, p_hash, p_now);
  SELECT * INTO ticket FROM kitchen_tickets
    WHERE order_id=p_order AND installation_id=scope.installation_id
      AND merchant_id=scope.merchant_id AND outlet_id=scope.outlet_id AND revision>0 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'TICKET_NOT_FOUND' USING ERRCODE='P0001'; END IF;
  IF ticket.revision IS DISTINCT FROM p_revision OR ticket.stage='ready' THEN
    RAISE EXCEPTION 'TICKET_REVISION_CONFLICT' USING ERRCODE='P0001';
  END IF;
  next_stage := CASE ticket.stage WHEN 'queued' THEN 'preparing' ELSE 'ready' END;
  INSERT INTO outbox_events (
    id, job_id, order_id, sale_id, topic, revision, payload, status, available_at, created_at
  ) VALUES (
    event_id, 'order.updated:' || p_order::text || ':' || (p_revision + 1),
    p_order, (ticket.event_payload->>'saleId')::uuid, 'order.updated', p_revision + 1,
    ticket.event_payload || jsonb_build_object('eventId',event_id,'revision',p_revision+1,
      'stage',next_stage,'createdAt',to_char(p_now AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')),
    'pending', p_now, p_now
  ) ON CONFLICT (order_id,revision,topic) DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'TICKET_REVISION_CONFLICT' USING ERRCODE='P0001'; END IF;
  RETURN event_id;
END;
$$;

REVOKE ALL ON kitchen_access, kitchen_tickets FROM PUBLIC, taukei_app;
REVOKE ALL ON FUNCTION taukei_route_ticket(), taukei_project_ticket(outbox_events), taukei_publish_ticket(),
  taukei_kitchen_scope(text,text,text,integer,text,timestamptz),
  api_kitchen_tickets(text,text,text,integer,text,timestamptz),
  api_advance_kitchen(text,text,text,integer,text,timestamptz,uuid,integer) FROM PUBLIC, taukei_app;
GRANT EXECUTE ON FUNCTION api_kitchen_tickets(text,text,text,integer,text,timestamptz),
  api_advance_kitchen(text,text,text,integer,text,timestamptz,uuid,integer) TO taukei_app;
