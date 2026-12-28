// Offline rehearsal only. Trusted fixture identities, single connected test account.
import { DatabaseSync } from 'node:sqlite'
import Stripe from 'stripe'
import { createHash } from 'node:crypto'

function requireMatch(ok, reason) {
  if (!ok) throw new Error(reason)
}

export function ledger(path, secret) {
  const db = new DatabaseSync(path)
  db.exec('PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000')
  const stripe = new Stripe('sk_test_fixture_only')
  db.exec(`
    CREATE TABLE IF NOT EXISTS orders (
      id TEXT PRIMARY KEY, outlet TEXT NOT NULL, amount INTEGER NOT NULL,
      intent TEXT UNIQUE, claimed INTEGER DEFAULT 0
    ) STRICT;
    CREATE TABLE IF NOT EXISTS entries (
      order_id TEXT PRIMARY KEY REFERENCES orders(id), source TEXT NOT NULL,
      actor TEXT NOT NULL, recorded TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
    ) STRICT;
    CREATE TABLE IF NOT EXISTS audit (
      order_id TEXT REFERENCES orders(id), actor TEXT NOT NULL, reason TEXT NOT NULL,
      recorded TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
    ) STRICT;
    CREATE TABLE IF NOT EXISTS refunds (
      request TEXT PRIMARY KEY, order_id TEXT NOT NULL REFERENCES entries(order_id),
      amount INTEGER NOT NULL CHECK(amount>0), provider_id TEXT UNIQUE
    ) STRICT;
    CREATE TABLE IF NOT EXISTS inbox (id TEXT PRIMARY KEY, digest TEXT NOT NULL) STRICT;
  `)
  const get = (sql,...args) => db.prepare(sql).get(...args)
  const write = (sql,...args) => db.prepare(sql).run(...args)
  function atomic(fn) {
    db.exec('BEGIN IMMEDIATE')
    try {
      const result = fn()
      db.exec('COMMIT')
      return result
    } catch (error) {
      db.exec('ROLLBACK')
      throw error
    }
  }
  function order(id) {
    const row = get('SELECT * FROM orders WHERE id=?',id)
    requireMatch(row,'unknown order')
    return row
  }
  const entry = id => get('SELECT * FROM entries WHERE order_id=?',id)
  const staff = new Map([['cashier-a','A'],['cashier-b','B']])
  function authorize(id,actor) {
    const row = order(id)
    requireMatch(!row.intent && staff.get(actor)===row.outlet,'unauthorized')
    return row
  }
  function callback(raw, header) {
    const event = stripe.webhooks.constructEvent(raw,header,secret)
    const obj = event?.data?.object
    const validRef = value => typeof value === 'string' && value.trim().length > 0
    requireMatch(validRef(obj?.metadata?.order) && validRef(obj.metadata.outlet),'missing order metadata')
    if (event.type==='refund.updated') requireMatch(validRef(obj.metadata.request),'missing refund metadata')
    requireMatch(event.account==='acct_fixture' && event.livemode===false &&
      obj.livemode===false && obj.currency==='myr' && obj.status==='succeeded' &&
      typeof event.id==='string' && event.id.length>0,'event scope')
    const digest = createHash('sha256').update(raw).digest('hex')
    return atomic(()=>{
      const prior = get('SELECT digest FROM inbox WHERE id=?',event.id)
      if (prior) {
        requireMatch(prior.digest===digest,'event conflict')
        return 'duplicate'
      }
      const row = order(obj.metadata.order)
      requireMatch(row.intent && row.outlet===obj.metadata.outlet,'order scope')
      let changed
      if (event.type==='payment_intent.succeeded' && obj.object==='payment_intent') {
        requireMatch(row.intent===obj.id && row.amount===obj.amount &&
          row.amount===obj.amount_received,'payment mismatch')
        changed = write("INSERT INTO entries(order_id,source,actor) VALUES(?,'provider',?) ON CONFLICT(order_id) DO NOTHING",row.id,event.id).changes
      } else {
        requireMatch(event.type==='refund.updated' && obj.object==='refund' &&
          obj.payment_intent===row.intent && typeof obj.id==='string' && obj.id.length>0,'refund scope')
        const pending = get('SELECT * FROM refunds WHERE request=?',obj.metadata.request)
        requireMatch(pending?.order_id===row.id && pending.amount===obj.amount &&
          (!pending.provider_id || pending.provider_id===obj.id),'refund mismatch')
        changed = write('UPDATE refunds SET provider_id=? WHERE request=? AND provider_id IS NULL',
          obj.id,pending.request).changes
      }
      write('INSERT INTO inbox VALUES(?,?)',event.id,digest)
      return changed ? 'posted' : 'duplicate'
    })
  }
  return {
    close:()=>db.close(), callback, entry,
    seed(id,outlet,amount,intent=null) {
      requireMatch(Number.isSafeInteger(amount) && amount>0 && (intent===null || !!intent),'order')
      write('INSERT INTO orders(id,outlet,amount,intent) VALUES(?,?,?,?)',id,outlet,amount,intent)
    },
    declare(id) {
      write('UPDATE orders SET claimed=1 WHERE id=? AND intent IS NULL',id)
    },
    verify(id,actor) {
      requireMatch(authorize(id,actor).claimed,'no declaration')
      return write("INSERT INTO entries(order_id,source,actor) VALUES(?,'staffQR',?) ON CONFLICT(order_id) DO NOTHING",id,actor).changes
    },
    flag(id,actor,reason) {
      authorize(id,actor)
      requireMatch(entry(id) && reason.trim(),'missing evidence')
      write('INSERT INTO audit(order_id,actor,reason) VALUES(?,?,?)',id,actor,reason)
    },
    review:id=>get('SELECT * FROM audit WHERE order_id=?',id),
    refund(id,key,amount) {
      return atomic(()=>{
        requireMatch(entry(id)?.source==='provider' && Number.isSafeInteger(amount) && amount>0 && key,'invalid refund')
        const prior = get('SELECT * FROM refunds WHERE request=?',key)
        if (prior) {
          requireMatch(prior.order_id===id && prior.amount===amount,'key conflict')
          return prior.provider_id ?? 'pending'
        }
        const reserved = get('SELECT coalesce(sum(amount),0) AS total FROM refunds WHERE order_id=?',id)
        requireMatch(amount<=order(id).amount-reserved.total,'excess')
        write('INSERT INTO refunds(request,order_id,amount) VALUES(?,?,?)',key,id,amount)
        return 'pending'
      })
    },
    report(outlet) {
      const result = { staffQR:0,provider:0,reversed:0,pending:0 }
      for (const row of db.prepare('SELECT source,sum(amount) AS total FROM entries JOIN orders ON orders.id=order_id WHERE outlet=? GROUP BY source').all(outlet))
        result[row.source]=row.total
      for (const row of db.prepare('SELECT provider_id,r.amount FROM refunds r JOIN orders o ON o.id=r.order_id WHERE outlet=?').all(outlet))
        result[row.provider_id?'reversed':'pending']+=row.amount
      return {...result,providerNet:result.provider-result.reversed}
    }
  }
}
