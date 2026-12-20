import unittest
from probe import exercise


class Probe(unittest.TestCase):
    def test_response_lost(self):
        puts = []

        def call(path, method, target, body=None):
            if method == "PUT":
                puts.append((target, body))
                if path == "old":
                    raise ConnectionResetError
                return 200, dict(applied=True, revision="42")
            if not puts:
                return 404, None
            return 200, dict(value=puts[0][1]["changes"][0]["value"], revision="42")

        self.assertTrue(exercise(["old", "new"], call))
        self.assertEqual(puts[0], puts[1])

    def test_stale_read(self):
        def stale(path, method, target, body=None):
            return 200, dict(revision="3", applied=True, value="stale")
        self.assertFalse(exercise(["a", "b"], stale))

    def test_no_quorum(self):
        self.assertFalse(exercise(["a", "b"], lambda *args: (503, None)))


if __name__ == "__main__":
    unittest.main()
