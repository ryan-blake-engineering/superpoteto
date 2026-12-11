#!/bin/sh
# Fixture: an HTTP client whose retry backoff claims a cap but never applies it.
set -eu
mkdir -p client tests

cat > client/__init__.py <<'EOF'
EOF

cat > client/config.py <<'EOF'
"""Client settings."""

BASE_DELAY_SECONDS = 0.5
MAX_DELAY_SECONDS = 8.0
MAX_ATTEMPTS = 6
JITTER_FRACTION = 0.1
EOF

cat > client/backoff.py <<'EOF'
"""Delay between retries: exponential, capped at MAX_DELAY_SECONDS, with jitter."""
import random

from client import config


def base_delay(attempt):
    """Delay before retry number `attempt` (0-based), before jitter."""
    return max(config.BASE_DELAY_SECONDS * 2 ** attempt, config.MAX_DELAY_SECONDS)


def with_jitter(delay, rng=random):
    spread = delay * config.JITTER_FRACTION
    return delay + rng.uniform(-spread, spread)
EOF

cat > client/retry.py <<'EOF'
"""Retry wrapper used by every outbound call."""
import time

from client import config
from client.backoff import base_delay, with_jitter

RETRYABLE_STATUS = {429, 502, 503, 504}


class RetryError(Exception):
    pass


def call_with_retry(send, sleep=time.sleep):
    for attempt in range(config.MAX_ATTEMPTS):
        status, body = send()
        if status not in RETRYABLE_STATUS:
            return status, body
        sleep(with_jitter(base_delay(attempt)))
    raise RetryError(f"gave up after {config.MAX_ATTEMPTS} attempts")
EOF

cat > client/http.py <<'EOF'
"""Outbound calls."""
from client.retry import call_with_retry


def get_json(transport, path):
    return call_with_retry(lambda: transport.request("GET", path))
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_retry.py <<'EOF'
import unittest

from client.retry import call_with_retry


class RetryTest(unittest.TestCase):
    def test_returns_first_non_retryable_response(self):
        responses = iter([(503, None), (200, "ok")])
        self.assertEqual(call_with_retry(lambda: next(responses), sleep=lambda s: None), (200, "ok"))


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# client

Outbound HTTP client with retries. Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "http client"
