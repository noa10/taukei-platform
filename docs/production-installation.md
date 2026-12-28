# Single-outlet installation qualification

Local development only. Keep the incumbent till authoritative. Do not activate this database or point a production DNS record at it.

## Tencent Lighthouse

Plan for the Singapore 2 vCPU, 4 GB, 60 GB Starter configuration. The supplied 26 Dec 2026 quote gives USD 28.80 for year one if eligible and USD 72 at renewal. Budget at renewal rates plus separate backups, monitoring, DNS and applicable taxes. Confirm eligibility, region approval, restore capacity and load on the selected image before ordering. Record measured peak RAM, disk headroom, backup duration and recovery under concurrent till and kitchen traffic. A quote proves none of these.

## Disposable enrollment

Use a fresh dedicated PostgreSQL cluster. Run `bash tests/enroll.sh` from the repository root with PostgreSQL 18 tools on PATH. It creates a private socket, runs the bootstrap and destroys its own test cluster. Never use the Docker fixture seed for enrollment.

The owner-only entry point is `db/bootstrap/outlet.sql`. Its psql inputs are site, host (staff DNS name only), merchant, outlet and operator_name. Site determines the merchant, outlet and owner identifiers. Existing runtime roles are refused. After migration 0004 later files commit separately. Discard a failed disposable cluster. Never retry on a partially enrolled database. The installation remains inactive and taukei_app has NOLOGIN. No initial password, session, shift, guest link, menu or device is issued.

## Trust boundaries

* Staff web builds require VITE_TAUKEI_INSTALLATION_ID and VITE_TAUKEI_STAFF_HOST. Keep all staff HTML and API paths behind device authentication. The browser origin check only prevents accidental startup. Do not serve staff assets on guest DNS.
* Keep API_HOST on loopback behind a TLS passthrough listener. API_ALLOWED_HOSTS must equal the enrolled host. Production requires the device certificate, key, CA and pins, a dedicated issuer and audience, secure cookies and a brand. Do not publish database or worker ports.
* GET /api/v1/catalog requires a staff bearer and device TLS. TAUKEI_STAFF_CATALOG defaults off. The read model covers published products, modifiers and table labels. It cannot authorize settlement. No guest route is approved. Keep public routing denied until an isolated QR service can verify expiring, revocable table grants.
* Android release defines TAUKEI_INSTALLATION, TAUKEI_STAFF_HOST and TAUKEI_TRANSPORT=mtls identify an intended destination only. Device proof, authenticated quotes and recovery against that destination remain outstanding. The test register remains debug only.
* Kitchen proof bytes target a 32-column ASCII fixture. Reject unsupported names. Never retry uncertain output automatically. Require separate receipt and kitchen paper, cut, failure, routing and operator checks before use.

## Supervised acceptance

Record build hashes, outlet, operator and independent witness. Reconcile a disposable order across ticket, payment, receipt and shift before and after interruption. Verify guest isolation, credential revocation, offline fallback and restore. Stop on any duplicate, lost record, ambiguous print or cash difference. Signed Android builds, physical equipment, region, funding, activation and live transactions need separate approval.

For the disposable HTTPS test, run `pnpm build` then `CATALOG_TLS_TEST=yes bash tests/enroll.sh` with OpenSSL 3 and TLS 1.3 capable curl. Port 14351 must be free. This test enables the role and catalog only inside the disposable cluster. Both API and worker must match the catalog grant with TAUKEI_STAFF_CATALOG. Mismatch or changed SQL fails readiness.
