#!/bin/sh
# Fixture: a gateway whose config-cache invalidation misses when the admin id differs in case from the cached id.
set -eu
mkdir -p gateway tests

cat > gateway/__init__.py <<'EOF'
EOF

cat > gateway/tenants.py <<'EOF'
"""Tenant ids. Requests and the admin panel both identify tenants by id, in any letter case."""


def normalize(tenant_id):
    """Canonical form of a tenant id: trimmed and lower-case."""
    return tenant_id.strip().lower()
EOF

cat > gateway/store.py <<'EOF'
"""Persistent tenant settings (a dict here; a database in production)."""
from gateway.tenants import normalize

DEFAULTS = {"rate_limit": 100, "burst": 20}

_ROWS = {}


def load(tenant_id):
    return {**DEFAULTS, **_ROWS.get(normalize(tenant_id), {})}


def save(tenant_id, key, value):
    key_id = normalize(tenant_id)
    _ROWS[key_id] = {**_ROWS.get(key_id, {}), key: value}


def reset():
    _ROWS.clear()
EOF

cat > gateway/events.py <<'EOF'
"""In-process publish/subscribe bus."""

_SUBSCRIBERS = {}


def subscribe(topic, handler):
    _SUBSCRIBERS.setdefault(topic, []).append(handler)


def publish(topic, **payload):
    for handler in _SUBSCRIBERS.get(topic, []):
        handler(**payload)
EOF

cat > gateway/cache.py <<'EOF'
"""Time-limited cache for tenant config."""
import time

TTL_SECONDS = 300


class TTLCache:
    def __init__(self, ttl=TTL_SECONDS, clock=time.monotonic):
        self._ttl = ttl
        self._clock = clock
        self._entries = {}

    def get(self, key):
        entry = self._entries.get(key)
        if entry is None:
            return None
        value, expires = entry
        if self._clock() >= expires:
            del self._entries[key]
            return None
        return value

    def put(self, key, value):
        self._entries[key] = (value, self._clock() + self._ttl)

    def delete(self, key):
        self._entries.pop(key, None)

    def clear(self):
        self._entries.clear()


CONFIG_CACHE = TTLCache()
EOF

cat > gateway/config.py <<'EOF'
"""Per-tenant config, read through the cache. Changes take effect at once: see gateway/invalidation.py."""
from gateway import store
from gateway.cache import CONFIG_CACHE


def config_for(tenant_key):
    """Config for `tenant_key`, which must already be normalized."""
    cached = CONFIG_CACHE.get(tenant_key)
    if cached is not None:
        return cached
    config = store.load(tenant_key)
    CONFIG_CACHE.put(tenant_key, config)
    return config
EOF

cat > gateway/invalidation.py <<'EOF'
"""Drops cached config when an admin changes a setting, so the next request reloads it."""
from gateway import events
from gateway.cache import CONFIG_CACHE


def _on_settings_changed(tenant_id, key):
    CONFIG_CACHE.delete(tenant_id)


def install():
    events.subscribe("settings.changed", _on_settings_changed)
EOF

cat > gateway/admin.py <<'EOF'
"""Admin panel actions."""
from gateway import events, store


def set_rate_limit(tenant_id, limit):
    if limit < 1:
        raise ValueError("limit must be positive")
    store.save(tenant_id, "rate_limit", limit)
    events.publish("settings.changed", tenant_id=tenant_id, key="rate_limit")
EOF

cat > gateway/ratelimit.py <<'EOF'
"""Fixed-window request counter per tenant."""


class Limiter:
    def __init__(self):
        self._counts = {}

    def allow(self, tenant_key, window, limit):
        count = self._counts.get((tenant_key, window), 0)
        if count >= limit:
            return False
        self._counts[(tenant_key, window)] = count + 1
        return True
EOF

cat > gateway/handlers.py <<'EOF'
"""Request entry point."""
import time

from gateway.config import config_for
from gateway.ratelimit import Limiter
from gateway.tenants import normalize

LIMITER = Limiter()


def handle(headers, now=time.time):
    tenant_key = normalize(headers["X-Tenant"])
    config = config_for(tenant_key)
    window = int(now() // 60)
    if not LIMITER.allow(tenant_key, window, config["rate_limit"]):
        return {"status": 429}
    return {"status": 200, "limit": config["rate_limit"]}
EOF

cat > gateway/app.py <<'EOF'
"""Wires the gateway together at start-up."""
from gateway import invalidation


def start():
    invalidation.install()
EOF

cat > tests/__init__.py <<'EOF'
EOF

cat > tests/test_gateway.py <<'EOF'
import unittest

from gateway import admin, app, handlers, store
from gateway.cache import CONFIG_CACHE

app.start()


class GatewayTest(unittest.TestCase):
    def setUp(self):
        store.reset()
        CONFIG_CACHE.clear()
        handlers.LIMITER = handlers.Limiter()

    def test_default_limit(self):
        self.assertEqual(handlers.handle({"X-Tenant": "acme"})["limit"], 100)

    def test_admin_change_applies_immediately(self):
        handlers.handle({"X-Tenant": "acme"})
        admin.set_rate_limit("acme", 5)
        self.assertEqual(handlers.handle({"X-Tenant": "acme"})["limit"], 5)

    def test_rejects_over_limit(self):
        admin.set_rate_limit("acme", 1)
        handlers.handle({"X-Tenant": "acme"}, now=lambda: 0)
        self.assertEqual(handlers.handle({"X-Tenant": "acme"}, now=lambda: 0)["status"], 429)


if __name__ == "__main__":
    unittest.main()
EOF

cat > README.md <<'EOF'
# gateway

API gateway with per-tenant rate limits. Admin changes take effect on the next request.
Run the tests with `python3 -m unittest`.
EOF

printf '__pycache__/\n*.pyc\n' > .gitignore

git init -q -b main
git config user.name "Eval Developer"
git config user.email developer@example.invalid
git add -A
git commit -q -m "api gateway"
