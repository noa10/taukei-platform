# Private RC1 health check

Run `node scripts/rc-health.mjs` from the release `src` directory on the staging host as the user who owns the gateway units. The project requires Node 24 or later. On the staging host, the standalone checker also passed all six offline tests and the live A/B check with Node v22.22.1. Use a Docker CLI pointed at the local engine with permission to list containers. The check takes no credentials or arguments.

Exit 0 prints `PASS RC1 a and b`. Exit 1 prints each failed slot and component to stderr. Each command or request has a five-second timeout. The check continues across failures and omits response bodies and command errors.

| Failure | Expected state |
| --- | --- |
| `unit` | The matching `taukei-rc1@a` or `taukei-rc1@b` user unit is active. |
| `docker` | The local Docker CLI can list the matching Compose project. |
| `db`, `api`, `worker` | Exactly one running healthy container for that service in `taukei-rc1-a` or `taukei-rc1-b`. |
| `readiness` | GET `/api/v1/health/ready` through IPv4 loopback gateway 45173 returns HTTP 200 with `ready`, `a`, `Synthetic a`. Port 45174 must return `ready`, `b`, `Synthetic b`. |
| `shift.html` | The gateway serves the shift guide page with HTTP 200. |
| `foreign origin` | The gateway returns HTTP 403 for a readiness request carrying the other gateway's Origin. |

The probe performs only status queries and GET requests. It does not verify authenticated roles, execute browser code, submit orders or restart services. See [RC1 containment](../RC1.md#containment) if a failure persists.

Run `node --test scripts/rc-health.test.mjs` for offline fixture tests. They need no Docker daemon, user units, ports or forwarding.
