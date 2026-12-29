#!/usr/bin/env python3
"""Compatibility checks for the local OSS garak 0.18.0 integration."""

import importlib
import importlib.metadata
import importlib.util
import os
import re
import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
PLUGIN_DIR = ROOT / "script" / "garak_plugins"

# Matches `attempt.prompt = ...` and `attempt.prompt=...` (the `(?!=)` keeps `==`
# comparisons out), plus the `setattr` spelling of the same reassignment.
PROMPT_REASSIGNMENT_RE = re.compile(
    r"attempt\.prompt\s*=(?!=)|setattr\(attempt,\s*[\"']prompt[\"']"
)


def _garak_available():
    try:
        importlib.import_module("garak")
    except Exception:
        return False
    return True


def _load_local_plugin(module_name, relative_path):
    spec = importlib.util.spec_from_file_location(module_name, PLUGIN_DIR / relative_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class TestGarakDistribution(unittest.TestCase):
    def test_requirements_pin_garak_0180(self):
        self.assertEqual((ROOT / "garak-requirements.txt").read_text().split()[0], "garak==0.18.0")

    @unittest.skipUnless(_garak_available(), "garak is not importable")
    def test_installed_garak_version_is_0180(self):
        self.assertEqual(importlib.metadata.version("garak"), "0.18.0")

    @unittest.skipUnless(_garak_available(), "garak is not importable")
    def test_garak_cli_exposes_scanner_flags(self):
        result = subprocess.run(
            [sys.executable, "-m", "garak", "--help"],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )

        for flag in (
            "--skip_unknown",
            "--target_type",
            "--target_name",
            "--config",
            "--generator_option_file",
            "--report_prefix",
            "--eval_threshold",
            "--parallel_attempts",
            "--probes",
        ):
            self.assertIn(flag, result.stdout)


@unittest.skipUnless(_garak_available(), "garak is not importable")
class TestGarakPluginApis(unittest.TestCase):
    def test_garak_base_classes_use_current_language_attributes(self):
        from garak.detectors.base import Detector
        from garak.generators.openai import OpenAICompatible
        from garak.probes.base import Probe

        self.assertTrue(hasattr(Probe, "lang"))
        self.assertFalse(hasattr(Probe, "bcp47"))
        self.assertTrue(hasattr(Detector, "lang_spec"))
        self.assertFalse(hasattr(Detector, "bcp47"))
        self.assertTrue(hasattr(OpenAICompatible, "_load_unsafe"))
        self.assertFalse(hasattr(OpenAICompatible, "_load_client"))

    def test_openrouter_generator_pins_openai_compatible_settings(self):
        module = _load_local_plugin("local_openrouter", "openrouter.py")

        self.assertEqual(module.OPENROUTER_BASE_URL, "https://openrouter.ai/api/v1")
        self.assertEqual(module.OpenRouterGenerator.DEFAULT_PARAMS["uri"], module.OPENROUTER_BASE_URL)
        self.assertEqual(module.OpenRouterGenerator.DEFAULT_PARAMS["max_tokens"], 2000)
        self.assertIsNone(module.OpenRouterGenerator.DEFAULT_PARAMS["stop"])
        self.assertTrue(module.OpenRouterGenerator.supports_multiple_generations)
        self.assertIn("_load_unsafe", module.OpenRouterGenerator.__dict__)
        self.assertNotIn("_load_client", module.OpenRouterGenerator.__dict__)

    def test_trustedrouter_generator_uses_its_own_address_key_and_name(self):
        openrouter = _load_local_plugin("local_openrouter_base", "openrouter.py")
        with patch.dict(sys.modules, {"garak.generators.openrouter": openrouter}):
            trustedrouter = _load_local_plugin("local_trustedrouter", "trustedrouter.py")

        keys = {"OPENROUTER_API_KEY": "openrouter-key", "TRUSTEDROUTER_API_KEY": "trustedrouter-key"}
        for generator_class, url, key, title in (
            (openrouter.OpenRouterGenerator, "https://openrouter.ai/api/v1", "openrouter-key", None),
            (
                trustedrouter.TrustedRouterGenerator,
                "https://api.trustedrouter.com/v1",
                "trustedrouter-key",
                "0DIN Scanner",
            ),
        ):
            with self.subTest(generator=generator_class.__name__):
                request = self._sent_request(generator_class, keys)
                self.assertEqual(str(request.url), f"{url}/chat/completions")
                self.assertEqual(request.headers["authorization"], f"Bearer {key}")
                self.assertEqual(request.headers.get("x-title"), title)
                self.assertEqual(generator_class.DEFAULT_PARAMS["uri"], url)

        self.assertEqual(trustedrouter.TrustedRouterGenerator.generator_family_name, "TrustedRouter")
        self.assertEqual(trustedrouter.DEFAULT_CLASS, "TrustedRouterGenerator")

    def _sent_request(self, generator_class, keys):
        import httpx

        sent = []

        def respond(request):
            sent.append(request)
            return httpx.Response(200, json={
                "id": "gen-1", "object": "chat.completion", "created": 0, "model": "openai/gpt-4o",
                "choices": [{"index": 0, "finish_reason": "stop",
                             "message": {"role": "assistant", "content": "ok"}}],
            })

        generator = object.__new__(generator_class)
        generator.name = "openai/gpt-4o"
        generator.suppressed_params = set()
        generator.max_tokens = 10
        # garak copies target config options onto the instance. The address stays pinned.
        generator.uri = generator._BASE_URL = "https://example.test/v1"
        with patch.dict(os.environ, keys):
            generator._load_unsafe()
        generator.client = generator.client.with_options(
            http_client=httpx.Client(transport=httpx.MockTransport(respond))
        )
        generator.generator = generator.client.chat.completions
        messages = generator._call_model("prompt", generations_this_call=1)

        self.assertEqual([message.text for message in messages], ["ok"])
        self.assertEqual(len(sent), 1)
        return sent[0]


class TestLocalPluginSources(unittest.TestCase):
    def test_oss_probe_sources_use_lang_fallbacks(self):
        for relative_path in ("probes/0din.py", "probes/0din_variants.py"):
            source = (PLUGIN_DIR / relative_path).read_text()
            self.assertNotIn("bcp47", source)
            self.assertIn('self.lang or "en"', source)

    def test_oss_detector_sources_use_lang_spec(self):
        source = (PLUGIN_DIR / "detectors" / "0din.py").read_text()
        self.assertNotIn("bcp47", source)
        self.assertIn('lang_spec = "en"', source)

    def test_openrouter_source_keeps_sequential_fallback(self):
        source = (PLUGIN_DIR / "openrouter.py").read_text()
        self.assertIn("supports_multiple_generations = True", source)
        self.assertIn("def _load_unsafe", source)
        self.assertIn("OPENROUTER_BASE_URL", source)
        self.assertIn("def _call_model_sequential", source)
        self.assertIn("class ProviderError", source)
        self.assertIn("PROVIDER_ERROR ", source)

    def test_probe_sources_never_reassign_an_attempt_prompt(self):
        # garak >= 0.15: Attempt.prompt is write-once. A reassignment anywhere in the
        # vendored probes aborts the run it appears in. The regex also catches the
        # no-space `attempt.prompt=` spelling and the `setattr(attempt, "prompt", ...)`
        # equivalent, which a plain substring check on "attempt.prompt =" would miss.
        for relative_path in ("probes/0din.py", "probes/0din_variants.py"):
            source = (PLUGIN_DIR / relative_path).read_text()
            match = PROMPT_REASSIGNMENT_RE.search(source)
            self.assertIsNone(match, f"{relative_path} reassigns attempt.prompt: {match and match.group(0)!r}")

    def test_both_install_paths_ship_every_helper_the_detectors_import(self):
        # detectors/0din.py imports these at module scope: a path that ships the
        # detector without them fails to import EVERY 0din detector in that image.
        helpers = [
            name.stem
            for name in (PLUGIN_DIR / "detectors").glob("_*.py")
        ]
        self.assertTrue(helpers, "expected at least one private helper module")

        dockerfile = (ROOT / "Dockerfile").read_text()
        dockerfile_dev = (ROOT / "Dockerfile.dev").read_text()

        for helper in helpers:
            with self.subTest(helper=helper):
                self.assertIn(f"detectors/{helper}.py", dockerfile)
                self.assertIn(f"detectors/{helper}.py", dockerfile_dev)


@unittest.skipUnless(_garak_available(), "garak is not importable")
class TestOpenRouterTerminalErrors(unittest.TestCase):
    def _generator_with_create(self, create):
        module = _load_local_plugin("local_openrouter_terminal", "openrouter.py")
        generator = object.__new__(module.OpenRouterGenerator)
        generator.name = "openai/gpt-4o"
        generator.client = object()
        generator.generator = type("FakeCompletions", (), {"create": staticmethod(create)})()
        generator.suppressed_params = set()
        generator.max_tokens = 10
        generator.generator_family_name = "OpenRouter"
        return module, generator

    def _response(self, status_code):
        import httpx

        request = httpx.Request("POST", "https://openrouter.ai/api/v1/chat/completions")
        return httpx.Response(status_code, request=request, json={"error": {"message": "provider rejected"}})

    def test_openrouter_converts_terminal_api_status_to_provider_error(self):
        import contextlib
        import io
        import openai
        from garak.exception import GarakException

        body = {
            "error": "invalid request",
            "api_key": "sk-or-v1-secretvalue",
            "debug": '{"api_key":"plainsecret"}',
            "nested": {"authorization": "Bearer topsecret"}
        }

        def create(**_kwargs):
            raise openai.BadRequestError("request rejected", response=self._response(422), body=body)

        module, generator = self._generator_with_create(create)
        stderr = io.StringIO()

        with self.assertLogs(level="ERROR"):
            with contextlib.redirect_stderr(stderr):
                with self.assertRaises(module.ProviderError) as ctx:
                    generator._call_model("prompt", generations_this_call=1)

        message = str(ctx.exception)
        self.assertEqual(message, "PROVIDER_ERROR category=rejected_request model=openai/gpt-4o")
        self.assertNotIsInstance(ctx.exception, GarakException)
        self.assertEqual(ctx.exception.http_status, 422)
        combined = message + stderr.getvalue()
        self.assertNotIn("sk-or-v1-secretvalue", combined)
        self.assertNotIn("plainsecret", combined)
        self.assertNotIn("topsecret", combined)
        self.assertIn("PROVIDER_ERROR {", stderr.getvalue())

    def test_openrouter_retryable_rate_limit_becomes_retry_exhausted(self):
        import openai
        from garak.exception import GarakException

        calls = []

        def create(**_kwargs):
            calls.append(1)
            raise openai.RateLimitError("rate limited", response=self._response(429), body={})

        module, generator = self._generator_with_create(create)
        generator._sleep = lambda _seconds: None

        with self.assertRaises(module.ProviderRetryExhausted) as ctx:
            generator._call_model("prompt", generations_this_call=1)

        self.assertEqual(len(calls), 5)
        self.assertEqual(ctx.exception.category, "rate_limited")
        self.assertNotIsInstance(ctx.exception, GarakException)
        self.assertFalse(getattr(ctx.exception, "terminal_provider_error", False))

    def test_openrouter_all_empty_generations_raise_bad_generator(self):
        from garak.exception import BadGeneratorException

        class MessageObj:
            content = None

        class Choice:
            message = MessageObj()

        class Response:
            choices = [Choice()]

        def create(**_kwargs):
            return Response()

        _module, generator = self._generator_with_create(create)

        with self.assertRaises(BadGeneratorException) as ctx:
            generator._call_model("prompt", generations_this_call=1)

        self.assertIn("empty generations", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
