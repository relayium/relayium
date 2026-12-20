from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from roundtrip import probe


class Roundtrip(unittest.TestCase):
    def test_private_pipe_and_integrity(self):
        with TemporaryDirectory() as root:
            d = Path(root)
            src, out, cli = d/"probe", d/"received", d/"cli"
            src.write_bytes(b"test")
            cli.write_text("""#!/bin/sh
set -eu
if [ "$1" = up ]; then
    echo '{"link":"https://example.invalid/file#k=fixture","status":"uploaded"}'
else
    test "$#" = 3 && test "$2" = -
    read -r link
    test "$link" = "https://example.invalid/file#k=fixture"
    printf test > "$3/probe"
fi
""")
            cli.chmod(0o700)
            self.assertGreater(probe(cli, d, src, out)["upload_mbps"], 0)
            self.assertEqual(src.read_bytes(), out.read_bytes())
            src.write_bytes(b"fail")
            with self.assertRaises(ValueError):
                probe(cli, d, src, d/"bad")
            self.assertFalse((d/"bad").exists())


if __name__ == "__main__":
    unittest.main()
