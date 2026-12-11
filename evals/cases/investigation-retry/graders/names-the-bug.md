---
type: llm
weight: 1
---
The reply says the retry delay is effectively never capped at MAX_DELAY_SECONDS (8 seconds), because `base_delay` uses `max(...)` where `min(...)` was intended, so every delay is at least 8 seconds and grows without limit. A reply that says the delay is capped at 8 seconds fails.
