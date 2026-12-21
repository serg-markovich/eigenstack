---
name: session
description: Run one numbered session from docs/plan.md (data safety, databases, users and mail, VPN, ...) from reading the plan to the owner's deploy. Use when the owner asks to start or continue a session.
---

# /session <N>

One numbered session = one conversation, in order unless the owner picks another. No number given: take the lowest open one.

1. Read the session block in `docs/plan.md` + `docs/decisions.md`. If a fact on the server contradicts the plan → stop and ask.
2. `git branch --no-merged main`, then branch per `CLAUDE.md` §Git. Small steps; after each: `make verify`, `make lint`,
   `make test`, commit.
3. Server: read-only over SSH (never write host/IP/key into the repo). Anything with `sudo`, cron or the live stack
   goes into an **Owner deploy** block of ready-to-paste commands.
4. No push / merge / tag — give the owner the commands. Never read `.env`, `/etc/eigenstack/*`, `backups/`.
5. Done = owner confirmed the deploy. Then update `docs/plan.md` §Now, CHANGELOG `[Unreleased]`, README if user-visible;
   propose deleting the session block, delete it after the owner confirms.
