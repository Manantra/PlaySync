import ssl
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from titles import metadata_tls_context, open_metadata


class MetadataTLSTests(unittest.TestCase):
    def tearDown(self):
        metadata_tls_context.cache_clear()

    @unittest.skipUnless(sys.platform == "darwin", "macOS CA bundle")
    def test_macos_trust_does_not_depend_on_build_machine_path(self):
        metadata_tls_context.cache_clear()
        with patch.dict("os.environ", {"SSL_CERT_FILE": "/nonexistent/build-machine/cert.pem",
                                       "SSL_CERT_DIR": "/nonexistent/build-machine/certs"}):
            context = metadata_tls_context()
            self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
            self.assertTrue(context.check_hostname)
            self.assertGreater(context.cert_store_stats()["x509_ca"], 0)
            with patch("titles.urllib.request.urlopen") as request:
                open_metadata("https://example.com/")
                self.assertIs(request.call_args.kwargs["context"], context)
