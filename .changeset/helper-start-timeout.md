---
"ewiz": patch
---

**The helper no longer gets stuck on "Starting helper…".** On a Mac under heavy load, one of the commands the helper runs when it starts could hang, and the helper waited on it forever before it was ready, so the panel never got past "Starting helper…". Those commands now give up after 10 seconds and the helper carries on.
