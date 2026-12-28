import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from cash import Rehearsal


class CashTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.lab = Rehearsal(self.root)
        self.addCleanup(lambda: self.lab.close())
        self.lab.device.execute("INSERT INTO cache VALUES('T5',7,50)")
        self.lab.server.execute("INSERT INTO tables VALUES('T5',7)")

    def prepare(self):
        self.lab.device.execute("UPDATE grant_data SET approved=1, prepared=1")

    def crash(self, operation):
        self.lab.close()
        result = subprocess.run([sys.executable, "-B", __file__, str(self.root), operation],
                                timeout=10, check=False)
        self.lab = Rehearsal(self.root)
        self.assertEqual(result.returncode, 73)

    def test_eligibility(self):
        for grant in [(0, 0), (0, 1), (1, 0)]:
            self.lab.device.execute("UPDATE grant_data SET approved=?, prepared=?", grant)
            with self.assertRaises(ValueError):
                self.lab.capture("a", 1500, 1)
        self.prepare()
        for kind in ("edit", "card", "qr", "booking"):
            with self.assertRaises(ValueError):
                self.lab.capture("a", 1500, 1, kind=kind)
        for amount in (0, -1, True, 1.5, 10001):
            with self.assertRaises(ValueError):
                self.lab.capture("a", amount, 1)
        for seat, tick in [("T5", 50), ("unknown", 1), (None, 100)]:
            with self.assertRaises(ValueError):
                self.lab.capture("a", 1500, tick, seat=seat)
        self.assertEqual(self.lab.reconcile(), 0)

    def test_expired_grant_stays_expired_after_clock_rollback(self):
        self.prepare()
        for tick in (100, 99):
            with self.assertRaisesRegex(ValueError, "device blocked"):
                self.lab.capture("a", 1500, tick)

    def test_write_interruption_and_double_replay(self):
        self.prepare()
        self.crash("during")
        self.assertEqual(self.lab.reconcile(), 0)
        self.crash("after")
        with self.assertRaisesRegex(ValueError, "not synchronized"):
            self.lab.reconcile()
        self.crash("lost_ack")
        self.lab.sync()
        self.lab.sync()
        self.assertEqual(self.lab.reconcile(), 10000)
        self.assertEqual(self.lab.server.execute("SELECT count(*) FROM ledger").fetchone(), (2,))
        self.assertEqual(self.lab.server.execute("SELECT revision FROM tables").fetchone(), (8,))

    def test_key_reuse_cache_and_clock(self):
        self.prepare()
        self.lab.capture("b", 8500, 10, seat="T5")
        self.lab.capture("b", 8500, 11, seat="T5")
        for token, amount, tick, seat in [("b", 8499, 12, "T5"), ("b", 8500, 12, None),
                                          ("c", 1, 12, "T5"), ("c", 1, 10, None)]:
            with self.assertRaises(ValueError):
                self.lab.capture(token, amount, tick, seat=seat)
        self.lab.sync()
        self.assertEqual(self.lab.reconcile(), 8500)

    def test_conflict_and_audited_resolution(self):
        self.prepare()
        self.crash("after")
        self.lab.server.execute("UPDATE tables SET revision=19")
        self.lab.sync()
        self.lab.sync()
        self.assertEqual(dict(self.lab.server.execute("SELECT state,sen FROM ledger")),
                         {"posted": 1500, "held": 8500})
        with self.assertRaisesRegex(ValueError, "unresolved"):
            self.lab.reconcile()
        for actor, reason in [("cashier", "checked"), ("supervisor-A", " ")]:
            with self.assertRaises(ValueError):
                self.lab.resolve_as_separate_cash("b", actor, reason)
        self.lab.resolve_as_separate_cash("b", "supervisor-A", "Matched separate slip 002")
        with self.assertRaises(ValueError):
            self.lab.resolve_as_separate_cash("b", "supervisor-A", "again")
        self.lab.sync()
        self.assertEqual(self.lab.reconcile(), 10000)
        self.assertEqual(self.lab.server.execute("SELECT revision FROM tables").fetchone(), (19,))
        self.lab.server.execute("DELETE FROM reviews")
        with self.assertRaisesRegex(ValueError, "audit missing"):
            self.lab.reconcile()

    def test_revocation_survives_restart_even_without_pending_orders(self):
        self.prepare()
        self.lab.server.execute("UPDATE authority SET active=0")
        for operation in (self.lab.sync, self.lab.reconcile):
            with self.assertRaisesRegex(ValueError, "revoked"):
                operation()
        self.lab.close()
        self.lab = Rehearsal(self.root)
        self.lab.server.execute("UPDATE authority SET active=1")
        with self.assertRaisesRegex(ValueError, "device blocked"):
            self.lab.capture("a", 1500, 1)
        self.prepare()
        self.lab.capture("a", 1500, 1)

    def test_first_replay_checks_stored_amount(self):
        self.prepare()
        self.lab.capture("a", 1500, 1)
        self.lab.device.execute("UPDATE queue SET sen=-1")
        with self.assertRaisesRegex(ValueError, "invalid cash order"):
            self.lab.sync()
        self.assertEqual(self.lab.server.execute("SELECT count(*) FROM ledger").fetchone(), (0,))

    def test_revocation_and_altered_replay(self):
        self.prepare()
        self.lab.capture("a", 1500, 1)
        self.lab.server.execute("UPDATE authority SET active=0")
        with self.assertRaisesRegex(ValueError, "revoked"):
            self.lab.sync()
        self.assertEqual(self.lab.server.execute("SELECT count(*) FROM ledger").fetchone(), (0,))
        self.lab.server.execute("UPDATE authority SET active=1")
        with self.assertRaisesRegex(ValueError, "device blocked"):
            self.lab.capture("b", 1500, 2)
        self.crash("lost_ack")
        self.lab.device.execute("UPDATE queue SET sen=1499")
        with self.assertRaisesRegex(ValueError, "payload conflict"):
            self.lab.sync()
        with self.assertRaises(ValueError):
            self.lab.reconcile()


def interrupt():
    os._exit(73)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[2] in {"during", "after", "lost_ack"}:
        lab = Rehearsal(Path(sys.argv[1]))
        if sys.argv[2] == "during":
            lab.capture("b", 8500, 1, seat="T5", before_commit=interrupt)
        elif sys.argv[2] == "after":
            lab.capture("a", 1500, 1)
            lab.capture("b", 8500, 2, seat="T5")
            interrupt()
        else:
            lab.sync(after_commit=interrupt)
    else:
        unittest.main()
