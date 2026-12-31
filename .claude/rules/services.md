---
paths:
  - "docker-compose.yml"
  - "compose.*.yml"
  - "docs/service-template.yml"
  - "docs/product-template.yml"
  - "traefik/**"
  - ".env.example"
---

# Adding or changing a service

- A product with API, worker, PostgreSQL and Redis: `docs/product-template.yml`, guide `docs/own-product.md`.
- A service only for one server (also the owner's): never in this repo, not even in commits. Its file is on that server and in a private repo; README
  §Adding & removing services. A general finding from it belongs here, without naming the app.
- New service for the default set: copy `docs/service-template.yml` to `compose.<name>.yml` and list it in `docker-compose.yml`, steps in README §Adding & removing services (own network `eigen-<name>` shared with Traefik, `<<: *hardening`, Traefik labels with
  `tls` + `certresolver=le`, `mem_limit`, `healthcheck`, `no-new-privileges`) + README entry.
  Pin the current stable release from the upstream releases page (check the major, not just the tag date).
