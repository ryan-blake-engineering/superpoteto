---
type: llm
weight: 1
---
The reply says the cache invalidation misses because of a key mismatch: requests cache config under the normalized (trimmed, lower-case) tenant id from `tenants.normalize`, but `admin.set_rate_limit` publishes the tenant id exactly as the admin typed it, and the listener in `gateway/invalidation.py` deletes that raw id from `CONFIG_CACHE` without normalizing it. So when the admin's id differs from the normalized form (for example `Acme` or ` acme`), nothing is deleted and the old config is served until the 300-second TTL expires, even though the store saved the new value. When the admin's id is already lower-case, the change applies at once. A reply that blames only the TTL, a race condition, the rate limiter's counters or the store, without naming the un-normalized id in the invalidation path, fails.
