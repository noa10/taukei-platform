-- Apply once as migration owner after 0008. No data-table grants to the application.
BEGIN;
CREATE FUNCTION public.api_installation_ready(site text, hosts text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT EXISTS (
    SELECT FROM public.installations i
    JOIN public.merchants m ON m.id=i.merchant_id
    JOIN public.outlets o ON o.id=i.outlet_id AND o.merchant_id=m.id
    WHERE i.installation_id=site AND i.active AND i.allowed_host=ANY(hosts)
      AND m.active AND o.active
  )
$$;
REVOKE ALL ON FUNCTION public.api_installation_ready(text,text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.api_installation_ready(text,text[]) TO taukei_app;
COMMIT;
