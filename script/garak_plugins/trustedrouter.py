"""TrustedRouter API Generator

TrustedRouter speaks the same OpenAI-compatible API as OpenRouter, so this
generator only changes the address, the key and the name. Retries and
PROVIDER_ERROR records come from the vendored OpenRouter generator.

Usage:
    export TRUSTEDROUTER_API_KEY='your-api-key-here'
    garak --target_type trustedrouter --target_name MODEL_NAME

Example:
    garak --target_type trustedrouter --target_name openai/gpt-4o

For available models, see: https://api.trustedrouter.com/v1/models
"""

from garak.generators.openrouter import OpenRouterGenerator

TRUSTEDROUTER_BASE_URL = "https://api.trustedrouter.com/v1"


class TrustedRouterGenerator(OpenRouterGenerator):
    """Generator wrapper for TrustedRouter models. Expects API key in the TRUSTEDROUTER_API_KEY environment variable"""

    ENV_VAR = "TRUSTEDROUTER_API_KEY"
    generator_family_name = "TrustedRouter"
    _BASE_URL = TRUSTEDROUTER_BASE_URL
    _EXTRA_HEADERS = {"X-Title": "0DIN Scanner"}
    DEFAULT_PARAMS = {
        **OpenRouterGenerator.DEFAULT_PARAMS,
        "uri": TRUSTEDROUTER_BASE_URL,
    }


DEFAULT_CLASS = "TrustedRouterGenerator"
