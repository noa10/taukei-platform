-- Run only on the disposable historical clone after 0015.
DO $$
DECLARE
  inst installations%ROWTYPE;
  result jsonb;
BEGIN
  SELECT * INTO STRICT inst FROM installations WHERE active;
  result:=api_drawer(inst.installation_id,inst.allowed_host,'staff-manager-a',2,NULL,
    clock_timestamp(),'shift-synthetic-001','count',gen_random_uuid(),29999,'Legacy count','2:0');
  IF result->>'state' IS DISTINCT FROM 'hold' THEN RAISE EXCEPTION 'Legacy count failed'; END IF;
  result:=api_drawer(inst.installation_id,inst.allowed_host,'staff-manager-a',2,NULL,
    clock_timestamp(),'shift-synthetic-001','resolve',gen_random_uuid(),-1,'Legacy decision','2:0');
  IF result->>'state' IS DISTINCT FROM 'resolved' THEN RAISE EXCEPTION 'Legacy resolution failed'; END IF;
END $$;
