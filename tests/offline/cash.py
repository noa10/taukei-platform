"""One synthetic device and shift. No production or network access."""
import sqlite3
from contextlib import contextmanager


@contextmanager
def transaction(db):
    db.execute("BEGIN IMMEDIATE")
    try:
        yield
        db.commit()
    except BaseException:
        db.rollback()
        raise


def check(condition, reason):
    if not condition:
        raise ValueError(reason)


class Rehearsal:
    def __init__(self, directory):
        self.device = sqlite3.connect(directory / "device.db", isolation_level=None)
        self.server = sqlite3.connect(directory / "server.db", isolation_level=None)
        for db in (self.device, self.server):
            db.execute("PRAGMA synchronous=FULL")
        self.device.executescript("""
            CREATE TABLE IF NOT EXISTS grant_data(
                approved INTEGER, prepared INTEGER, last_tick INTEGER, expires INTEGER);
            INSERT INTO grant_data SELECT 0,0,0,100 WHERE NOT EXISTS(SELECT 1 FROM grant_data);
            CREATE TABLE IF NOT EXISTS cache(seat TEXT PRIMARY KEY, revision INTEGER, expires INTEGER);
            CREATE TABLE IF NOT EXISTS queue(
                token TEXT PRIMARY KEY, sen INTEGER, seat TEXT, revision INTEGER,
                state TEXT DEFAULT 'pending');
        """)
        self.server.executescript("""
            CREATE TABLE IF NOT EXISTS authority(active INTEGER);
            INSERT INTO authority SELECT 1 WHERE NOT EXISTS(SELECT 1 FROM authority);
            CREATE TABLE IF NOT EXISTS tables(seat TEXT PRIMARY KEY, revision INTEGER);
            CREATE TABLE IF NOT EXISTS ledger(
                token TEXT PRIMARY KEY, sen INTEGER, seat TEXT, revision INTEGER, state TEXT);
            CREATE TABLE IF NOT EXISTS reviews(
                token TEXT PRIMARY KEY, actor TEXT, reason TEXT, recorded TEXT DEFAULT CURRENT_TIMESTAMP);
        """)

    def close(self):
        self.device.close()
        self.server.close()

    @staticmethod
    def validate(token, sen):
        check(type(token) is str and token.strip() and type(sen) is int and 0 < sen <= 10000,
              "invalid cash order")

    def capture(self, token, sen, tick, *, seat=None, kind="new_cash", before_commit=None):
        self.validate(token, sen)
        check(kind == "new_cash", "offline operation denied")
        # Keep observed time even if eligibility fails or the order rolls back.
        check(type(tick) is int, "device blocked")
        self.device.execute("UPDATE grant_data SET last_tick=max(last_tick,?)", (tick,))
        with transaction(self.device):
            approved, ready, last, expiry = self.device.execute("SELECT * FROM grant_data").fetchone()
            check(approved and ready and type(tick) is int and last <= tick < expiry, "device blocked")
            prior = self.device.execute("SELECT sen,seat FROM queue WHERE token=?", (token,)).fetchone()
            if prior:
                check(prior == (sen, seat), "key reused")
                return
            revision = None
            if seat is not None:
                cached = self.device.execute(
                    "SELECT revision FROM cache WHERE seat=? AND expires>?", (seat, tick)).fetchone()
                check(cached, "table ineligible")
                revision = cached[0]
                self.device.execute("DELETE FROM cache WHERE seat=?", (seat,))
            self.device.execute("INSERT INTO queue(token,sen,seat,revision) VALUES(?,?,?,?)",
                                (token, sen, seat, revision))
            if before_commit:
                before_commit()

    def check_authority(self):
        if self.server.execute("SELECT active FROM authority").fetchone() != (1,):
            # Persist the observed revocation independently of server rollback.
            self.device.execute("UPDATE grant_data SET approved=0")
            raise ValueError("revoked")

    def sync(self, after_commit=None):
        self.check_authority()  # Also check when the queue is empty.
        for token, sen, seat, revision in self.device.execute(
                "SELECT token,sen,seat,revision FROM queue WHERE state IN ('pending','held')").fetchall():
            self.validate(token, sen)
            check((seat is None and revision is None) or
                  (isinstance(seat, str) and seat and type(revision) is int), "invalid table")
            with transaction(self.server):
                self.check_authority()
                prior = self.server.execute("SELECT * FROM ledger WHERE token=?", (token,)).fetchone()
                if prior:
                    check(prior[:4] == (token, sen, seat, revision), "payload conflict")
                    state = prior[4]
                else:
                    state = "posted"
                    if seat is not None:
                        changed = self.server.execute(
                            "UPDATE tables SET revision=revision+1 WHERE seat=? AND revision=?",
                            (seat, revision)).rowcount
                        if not changed:
                            state = "held"
                    self.server.execute("INSERT INTO ledger VALUES(?,?,?,?,?)",
                                        (token, sen, seat, revision, state))
            if after_commit:
                after_commit()
            self.device.execute("UPDATE queue SET state=? WHERE token=?", (state, token))

    def resolve_as_separate_cash(self, token, actor, reason):
        check(actor == "supervisor-A" and isinstance(reason, str) and reason.strip(), "review denied")
        with transaction(self.server):
            self.check_authority()
            changed = self.server.execute(
                "UPDATE ledger SET state='separate' WHERE token=? AND state='held'", (token,)).rowcount
            check(changed, "no held order")
            self.server.execute("INSERT INTO reviews(token,actor,reason) VALUES(?,?,?)",
                                (token, actor, reason))

    def reconcile(self):
        self.check_authority()
        queued = self.device.execute("SELECT * FROM queue ORDER BY token").fetchall()
        remote = self.server.execute("SELECT * FROM ledger ORDER BY token").fetchall()
        check(queued == remote, "not synchronized")
        for token, _, _, _, state in remote:
            if state == "separate":
                check(self.server.execute("SELECT 1 FROM reviews WHERE token=?", (token,)).fetchone(),
                      "audit missing")
            else:
                check(state == "posted", "unresolved")
        return sum(row[1] for row in remote)
