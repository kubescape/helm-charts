"""Digest checks use simulated registry responses and require no network."""

from pathlib import Path
import runpy
import subprocess
import unittest
from unittest.mock import patch


resolve_digest = runpy.run_path(str(Path(__file__).with_name("allowlist-drift.py")))["resolve_digest"]


class DigestLookupTest(unittest.TestCase):
    image = "example.com/node-agent:v1"

    def test_incomplete_lookup_cannot_report_coverage(self):
        for response in (
            subprocess.CalledProcessError(1, "skopeo"),
            subprocess.CompletedProcess([], 0, "invalid JSON"),
            subprocess.CompletedProcess([], 0, "{}"),
            subprocess.CompletedProcess([], 0, '{"Digest":"sha256:short"}'),
            subprocess.TimeoutExpired("skopeo", 30),
            FileNotFoundError("skopeo"),
        ):
            with self.subTest(response=response), patch("subprocess.run", side_effect=[response]):
                with self.assertRaises(SystemExit) as failure:
                    resolve_digest(self.image)
                self.assertIn(self.image, str(failure.exception))

    def test_digest_matches_allowlist_format(self):
        digest = "a" * 64
        result = subprocess.CompletedProcess([], 0, '{"Digest":"sha256:' + digest + '"}')
        with patch("subprocess.run", return_value=result):
            self.assertEqual(resolve_digest(self.image), digest)
