"""Notice a gateway between Claude Code and Anthropic, so a run records what its traffic went through.

Claude Burst (https://github.com/andrewbakercloudscale/claude-burst) sits between Claude Code and Anthropic. Its
pauseless compaction shortens what is sent, and its failover can route a request to another model. Either one changes
what an eval measures, so the runner records Burst's state and warns when it is running.

Burst installs in one of two modes. Transparent mode redirects api.anthropic.com machine-wide through /etc/hosts, so
every request goes through it. Base-url mode sets ANTHROPIC_BASE_URL in ~/.claude/settings.json, so only processes
that read that file do. Eval sandboxes do: checked on 2026-12-13 with Claude Code 2.1.345, with and without the variable
in the runner's own environment.
"""
import json
import os
import pathlib
import urllib.error
import urllib.parse
import urllib.request

BURST_API = "http://127.0.0.1:7788/api/GetAutoCompactionThreshold"
PROBE_TIMEOUT_SECONDS = 1.0
HOSTS = pathlib.Path("/etc/hosts")
CLAUDE_SETTINGS = pathlib.Path.home() / ".claude" / "settings.json"
TRANSPARENT_MARKER = "# BEGIN claude-burst hosts"
BURST_GATEWAY_HOSTS = {("127.0.0.1", 7777), ("localhost", 7777)}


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


def burst_mode(hosts=HOSTS, settings=CLAUDE_SETTINGS):
    """"transparent", "base-url" or None, read from the files Burst's installer writes."""
    try:
        if any(line.strip() == TRANSPARENT_MARKER for line in hosts.read_text().splitlines()):
            return "transparent"
    except OSError:
        pass
    try:
        env = json.loads(settings.read_text()).get("env") or {}
    except (OSError, json.JSONDecodeError, UnicodeDecodeError, AttributeError):
        return None
    parts = urllib.parse.urlsplit(str(env.get("ANTHROPIC_BASE_URL") or ""))
    try:
        if (parts.hostname, parts.port) in BURST_GATEWAY_HOSTS:
            return "base-url"
    except ValueError:
        pass
    return None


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
    burst = burst_state(folder)
    if burst["running"]:
        burst = {**burst, "mode": burst_mode()}
    return {"burst": burst, "base_url": base_url_host()}


MODE_NOTES = {
    "transparent": "in transparent mode every request goes through it, eval sandboxes included.",
    "base-url": "in base-url mode Claude Code sessions go through it, eval sandboxes included.",
}


def warnings(gateway):
    """One line per way the gateway can change what this run measures."""
    found = []
    burst = gateway["burst"]
    if burst["running"]:
        note = MODE_NOTES.get(burst.get("mode"), "its install mode is unknown.")
        found.append(f"Claude Burst is running; {note} Its failover can answer with another model: check each "
                     "run's `models`, and ~/.config/claude-burst/metrics.jsonl for what Burst itself routed.")
        threshold = burst.get("compaction_threshold")
        if threshold:
            found.append(f"Claude Burst compacts what is sent at {threshold:,} tokens: runs past it are measured "
                         "after Burst's summary, not Claude Code's.")
    if gateway["base_url"]:
        found.append(f"ANTHROPIC_BASE_URL points at {gateway['base_url']}: requests go through that gateway.")
    return found
