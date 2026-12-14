"""Package integrity checks; these do not import or execute garak."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class WheelIntegrityTest(unittest.TestCase):
    def test_garak_is_pinned_to_one_reviewed_wheel(self):
        requirement = (ROOT / 'garak-requirements.txt').read_text().strip()
        # Reviewed against the wheel bytes and PyPI's release metadata.
        self.assertEqual(requirement, 'garak==0.18.0 --hash=sha256:'
                         '011e97f1c4d07a64c4313cadf48b07ee41e6b17d35ebb2f88cb9546366d4c762')

    def test_builds_install_the_verified_artifact(self):
        for filename in ('Dockerfile', 'Dockerfile.dev', '.github/workflows/ci.yml'):
            with self.subTest(filename=filename):
                text = (ROOT / filename).read_text()
                download = re.search(r'pip download [^\n]*garak-requirements\.txt', text)
                if download is None:
                    self.fail('missing verified wheel download')
                for flag in ('--require-hashes', '--no-deps', '--only-binary=:all:'):
                    self.assertIn(flag, download.group().split())
                self.assertRegex(text[download.end():], r'pip install .*garak-\*\.whl')
                self.assertNotRegex(text, r'pip install [^\n]*-r [^\n]*garak-requirements.txt')
