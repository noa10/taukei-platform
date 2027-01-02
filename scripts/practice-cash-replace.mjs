// Generate a transaction for an already-provisioned, matching private Central
// synthetic rehearsal only. This generator never connects to PostgreSQL.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const hash = value => createHash('sha256').update(value).digest('hex');
const sourceHash = 'ab26830815392647ef054a5674e6fc8dc8bd0d9562bd5069fbf6806d8d90088b';
const bodyHash = '4ba01e34ee01ad5987ee33189b570ca6a4d19401e29157857e804b48fa49f46a';
const previousBodies = new Set([
  '387064d0e54df6cc37b1cf3932e5c47084cafdc64098bd5eaeacbf0e31e9cf38',
  '9c39871e809269a9779ee2227beaa45bdd242af4c44b2f3df782c52e8e7a7bcf',
  '8814d03caff25a7d9b15c6e8f12890b729f46db98fd5d4c1e007b5b6ed05420b',
]);
const tables = "('practice_receipts','practice_abandonments','practice_attempts','practice_witnesses','practice_inspections')";
const tableFilter = `c.relnamespace='public'::regnamespace AND c.relname IN ${tables}`;
// PostgreSQL 18 canonical metadata, derived independently from the matching
// reviewed fresh-only table DDL, not learned from the destination database.
export const tableContractSql = `SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity) ORDER BY c.relname)
 FROM pg_class c WHERE ${tableFilter}),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
 FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
 LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum WHERE ${tableFilter}),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
 FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid WHERE ${tableFilter}),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,i.indexrelid::regclass::text)
 FROM pg_class c JOIN pg_index i ON i.indrelid=c.oid WHERE ${tableFilter})
)::text,'UTF8')),'hex')`;
const tableContract = '7437e8f1b983b014efc653b59b68efdb27642fc7a8860670e1c4b1d0a6aa1e61';
const signature = 'public.practice_cash(text,text,text,integer,text,text,jsonb)';

export function replacementSql(database, previous, source) {
  if (!/^[A-Za-z0-9_-]{1,63}$/.test(database) || !previousBodies.has(previous))
    throw new Error('Supply the independent rehearsal database name and a supported recorded old body SHA256');
  if (hash(source) !== sourceHash || !/^[a-f0-9]{64}$/.test(tableContract))
    throw new Error('Unreviewed practice fixture source or metadata contract');
  const matches = [...source.matchAll(/^CREATE FUNCTION practice_cash\([^\n]*\)\n[\s\S]*?\bAS \$\$([\s\S]*?)\$\$;/gm)];
  if (matches.length !== 1 || hash(matches[0][1]) !== bodyHash)
    throw new Error('Unexpected practice_cash definition or digest');
  const definition = matches[0][0].replace('CREATE FUNCTION practice_cash(', 'CREATE OR REPLACE FUNCTION public.practice_cash(');
  const verify = expected => `DO $verify$ DECLARE owner_oid oid; fn_oid oid;
BEGIN
 SELECT relowner INTO owner_oid FROM pg_class WHERE oid='public.installations'::regclass;
 fn_oid:=to_regprocedure('${signature}');
 IF current_database() <> '${database}' OR current_user::regrole::oid IS DISTINCT FROM owner_oid
 OR (SELECT relowner FROM pg_class WHERE oid='public.payments'::regclass) IS DISTINCT FROM owner_oid
 OR (SELECT count(*) FROM public.installations)<>1 OR NOT EXISTS(SELECT FROM public.installations
   WHERE installation_id='central' AND allowed_host='pos.example.org' AND outlet_id='outlet-central' AND merchant_id='merchant-central' AND active)
 OR to_regclass('public.practice_opening_intents') IS NOT NULL
 OR to_regnamespace('strict_catalog') IS NOT NULL OR to_regprocedure('public.synthetic_site_ready()') IS NOT NULL
 THEN RAISE EXCEPTION 'Expected matching stopped Central synthetic rehearsal and recorded database owner'; END IF;
 IF (${tableContractSql}) IS DISTINCT FROM '${tableContract}'
 OR (SELECT count(*) FROM pg_class c WHERE ${tableFilter} AND c.relowner=owner_oid AND c.relkind='r')<>5
 OR EXISTS (SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE ${tableFilter} AND a.grantee<>owner_oid)
 OR EXISTS (SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid CROSS JOIN LATERAL aclexplode(a.attacl) x
   WHERE ${tableFilter} AND x.grantee<>owner_oid)
 THEN RAISE EXCEPTION 'Practice table contract or grants differ'; END IF;
 IF NOT EXISTS(SELECT FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang WHERE p.oid=fn_oid
   AND p.proowner=owner_oid AND p.prorettype='jsonb'::regtype AND p.prosecdef AND p.provolatile='v' AND l.lanname='plpgsql'
   AND p.proconfig=ARRAY['search_path=pg_catalog, public, pg_temp']
   AND encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')='${expected}'
   AND has_function_privilege('taukei_app',p.oid,'EXECUTE')
   AND NOT EXISTS(SELECT FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE a.grantee<>p.proowner
     AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable)))
 THEN RAISE EXCEPTION 'Practice function owner, metadata, grants or expected body digest differ'; END IF;
END $verify$;`;
  return `-- Reviewed replace-only procedure for private synthetic rehearsal; no table DDL or writes.\nBEGIN;\nSET LOCAL search_path=pg_catalog,public;\nSET LOCAL TimeZone='UTC';\nSET LOCAL DateStyle='ISO, YMD';\nLOCK TABLE public.installations,public.practice_receipts,public.practice_abandonments,public.practice_attempts,public.practice_witnesses,public.practice_inspections IN SHARE MODE;\n${verify(previous)}\n${definition}\nREVOKE ALL ON FUNCTION ${signature} FROM PUBLIC;\nGRANT EXECUTE ON FUNCTION ${signature} TO taukei_app;\n${verify(bodyHash)}\nCOMMIT;\n`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.length !== 4) throw new Error('Usage: practice-cash-replace.mjs RECORDED_DATABASE RECORDED_OLD_BODY_SHA256');
  process.stdout.write(replacementSql(process.argv[2], process.argv[3], readFileSync(new URL('../tests/practice-cash.sql', import.meta.url), 'utf8')));
}
