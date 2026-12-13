"""Notice a gateway between Claude Code and Anthropic, so a run records what its traffic went through.

Claude Burst (https://github.com/andrewbakercloudscale/claude-burst) intercepts Claude Code's requests machine-wide.
Its pauseless compaction shortens what is sent, and its failover can route a request to another model. Either one
changes what an eval measures, so the runner records Burst's state and warns when it is running.
"""
import json
import os
import urllib.error
import urllib.parse
import urllib.request

BURST_API = "http://127.0.0.1:7788/api/GetAutoCompactionThreshold"
PROBE_TIMEOUT_SECONDS = 1.0


def burst_state(folder, opener=urllib.request.urlopen):
    """Whether Burst is running, and the compaction threshold it applies to `folder` (0 when off)."""
    url = f"{BURST_API}?{urllib.parse.urlencode({'folder': str(folder)}, quote_via=urllib.parse.quote)}"
    try:
        with opener(url, timeout=PROBE_TIMEOUT_SECONDS) as response:
            body = response.read()
    except (urllib.error.URLError, OSError, ValueError):
        return {"running": False}
    try:
        data = json.loads(body)
    except (json.JSONDecodeError, UnicodeDecodeError):
        data = {}
    if not isinstance(data, dict):
        data = {}
    return {"running": True, "compaction_threshold": data.get("threshold"), "compaction_source": data.get("source")}


def base_url_host(env=os.environ):
    """Scheme, host and port of ANTHROPIC_BASE_URL, without credentials, path or query; None when unset."""
    value = env.get("ANTHROPIC_BASE_URL")
    if not value:
        return None
    parts = urllib.parse.urlsplit(value)
    host = parts.hostname or ""
    port = f":{parts.port}" if parts.port else ""
    return f"{parts.scheme}://{host}{port}"


def state(folder):
    return {"burst": burst_state(folder), "base_url": base_url_host()}


def warnings(gateway):
    """One line per way the gateway can change what this run measures."""
    found = []
    burst = gateway["burst"]
    if burst["running"]:
        found.append("Claude Burst is running: its failover can answer with another model. Check each run's `models`.")
        threshold = burst.get("compaction_threshold")
        if threshold:
            found.append(f"Claude Burst compacts what is sent at {threshold:,} tokens: runs past it are measured "
                         "after Burst's summary, not Claude Code's.")
    if gateway["base_url"]:
        found.append(f"ANTHROPIC_BASE_URL points at {gateway['base_url']}: requests go through that gateway.")
    return found
