"""Disposable TK-027/028 model. One place per booking, synthetic server ticks."""
import sqlite3
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from threading import Barrier


class Pickup(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = folder.name + '/slots.db'
        with closing(sqlite3.connect(self.path)) as db:
            db.executescript("""
                CREATE TABLE slots(id TEXT PRIMARY KEY, free INTEGER CHECK(free BETWEEN 0 AND 1));
                INSERT INTO slots VALUES ('A',1),('B',1);
                CREATE TABLE bookings(id INTEGER PRIMARY KEY, owner TEXT, request TEXT,
                    slot TEXT, cancellation TEXT, UNIQUE(owner,request));
            """)

    def book(self, owner, key, slot='A', now=1, bulk=False):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT id,slot FROM bookings WHERE owner=? AND request=?',
                             (owner, key)).fetchone()
            if row:
                return row[0] if row[1] == slot and not bulk else 'conflict'
            if bulk:
                return 'manual'
            if now >= 10:
                return 'elapsed'
            if not db.execute('UPDATE slots SET free=free-1 WHERE id=? AND free>0',
                              (slot,)).rowcount:
                return 'unavailable'
            return db.execute('INSERT INTO bookings(owner,request,slot) VALUES (?,?,?)',
                              (owner, key, slot)).lastrowid

    def cancel(self, owner, booking, key, now=2):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT slot,cancellation FROM bookings WHERE id=? AND owner=?',
                             (booking, owner)).fetchone()
            if not row:
                return 'denied'
            slot, prior = row
            if prior is not None:
                return 'recovered' if prior == key else 'repeat'
            if now >= 10:
                return 'late'
            db.execute('UPDATE bookings SET cancellation=? WHERE id=?', (key, booking))
            db.execute('UPDATE slots SET free=free+1 WHERE id=?', (slot,))
            return 'released'

    def race(self, action):
        barrier = Barrier(2, timeout=5)

        def run(value):
            barrier.wait()
            return action(value)

        with ThreadPoolExecutor(2) as pool:
            return list(pool.map(run, ['x', 'y']))

    def test_final_place(self):
        results = self.race(lambda guest: self.book(guest, 'same-key'))
        self.assertCountEqual(results, [1, 'unavailable'])
        owner = 'xy'[results.index(1)]
        self.assertEqual(self.book(owner, 'same-key', now=11), 1)
        self.assertEqual(self.book(owner, 'same-key', 'B'), 'conflict')
        self.assertEqual(self.book('other', 'new', 'B'), 2)

    def test_boundaries(self):
        self.assertEqual(self.book('x', 'bulk', bulk=True), 'manual')
        for tick in (10, 11):
            self.assertEqual(self.book('x', 'old', now=tick), 'elapsed')
        self.assertEqual(self.book('x', 'ok', now=9), 1)

    def test_owner_and_cutoff(self):
        booking = self.book('x', 'first')
        self.assertEqual(self.cancel('y', booking, 'foreign'), 'denied')
        for tick in (10, 11):
            self.assertEqual(self.cancel('x', booking, 'late', tick), 'late')
        self.assertEqual(self.book('y', 'next'), 'unavailable')

    def test_single_release(self):
        booking = self.book('x', 'first')
        results = self.race(lambda key: self.cancel('x', booking, key))
        self.assertCountEqual(results, ['released', 'repeat'])
        key = 'xy'[results.index('released')]
        self.assertEqual(self.book('y', 'next'), 2)
        self.assertEqual(self.cancel('x', booking, key, now=11), 'recovered')
        self.assertEqual(self.book('x', 'third'), 'unavailable')


if __name__ == '__main__':
    unittest.main()
