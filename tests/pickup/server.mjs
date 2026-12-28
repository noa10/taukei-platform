import { createRequire } from 'node:module'
import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'
import { randomUUID } from 'node:crypto'

const { Pool } = createRequire(new URL('../../apps/api/package.json', import.meta.url))('pg')

// Disposable guest sessions only. No staff credentials or public listener.
export async function start() {
  if (!/^\/tmp\/taukei-pickup\.[a-zA-Z0-9]{8}$/.test(process.env.PGHOST ?? ''))
    throw Error('Run via tests/pickup-lab.sh')
  const db = new Pool({ host: process.env.PGHOST, database: process.env.PGDATABASE,
    port: Number(process.env.PGPORT), user: process.env.PGUSER })
  const page = await readFile(new URL('./index.html', import.meta.url))
  const guests = new Map()
  const cookie = 'guest_' + randomUUID()
  let origin, host
  const server = createServer(async (req, res) => {
    res.setHeader('Cache-Control', 'no-store')
    const send = (status, data) => {
      res.writeHead(status, {'Content-Type':'application/json'})
      res.end(JSON.stringify(data))
    }
    if (!host || req.headers.host !== host) return send(403, 'origin')
    const pair = req.headers.cookie?.split('; ').find(v => v.startsWith(cookie + '='))
    let guest = pair?.slice(cookie.length + 1)
    if (req.method === 'GET' && (req.url === '/' || req.url === '/session')) {
      if (!guests.has(guest)) {
        guest = randomUUID()
        guests.set(guest, randomUUID())
        res.setHeader('Set-Cookie', cookie+'='+guest+'; HttpOnly; SameSite=Strict; Path=/')
      }
      if (req.url === '/session') return send(200, guests.get(guest))
      res.writeHead(200, {'Content-Type':'text/html; charset=utf-8'})
      return res.end(page.toString().replace('SESSION_SCOPE', guests.get(guest)))
    }
    if (!guests.has(guest)) return send(401, 'guest required')
    if (req.headers['x-scope'] !== guests.get(guest)) return send(403, 'session changed')
    try {
      if (req.method === 'GET' && req.url === '/pickup') {
        const { rows } = await db.query(`
          SELECT id, capacity - (SELECT count(*) FROM reservations
            WHERE slot=s.id AND cancelled_by_request IS NULL)::int AS remaining
          FROM slots s WHERE published AND cutoff>clock_timestamp() ORDER BY id`)
        const history = await db.query(`
          SELECT id,slot,cancelled_by_request IS NOT NULL AS cancelled
          FROM reservations WHERE guest=$1 ORDER BY id`, [guest])
        return send(200, {slots:rows, history:history.rows})
      }
      if (req.method !== 'POST' || req.headers.origin !== origin) return send(403, 'origin')
      const match = /^\/pickup\/(book|cancel)\/([A-Z]|[1-9][0-9]{0,14})$/.exec(req.url)
      const key = req.headers['idempotency-key']
      if (!match || !/^[0-9a-f-]{36}$/.test(key ?? '')) return send(400, 'invalid')
      const [, action, target] = match
      const book = action === 'book'
      if (book !== /^[A-Z]$/.test(target)) return send(400, 'invalid')
      const result = await db.query(book
        ? 'SELECT reserve_place($1,$2,$3) AS outcome'
        : 'SELECT cancel_place($1,$3,$2) AS outcome', [guest,key,target])
      const value = result.rows[0].outcome
      if (/^([0-9]+|released|recovered)$/.test(value)) return send(200,value)
      if (value === 'denied') return send(404,value)
      send(value === 'invalid' ? 400 : 409,value)
    } catch (error) {
      console.error('Pickup fixture failed', error.code ?? error.name)
      send(503, 'unknown')
    }
  })
  await new Promise((resolve,reject) => {
    server.once('error',reject)
    server.listen(0,'127.0.0.1',()=>{
      host = '127.0.0.1:' + server.address().port
      origin = 'http://' + host
      resolve()
    })
  })
  return {origin, async stop() {
    await new Promise(resolve => server.close(resolve))
    await db.end()
  }}
}
