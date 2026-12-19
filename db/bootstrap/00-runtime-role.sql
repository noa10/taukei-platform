-- Run as the installation's migration owner before applying migrations.
-- The login password is set by the operator and is never stored in this file.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'taukei_app') THEN
    CREATE ROLE taukei_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
  END IF;
END
$$;
