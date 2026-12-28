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
- New service: copy `docs/service-template.yml` to `compose.<name>.yml` and list it in `docker-compose.yml`, steps in README §Adding & removing services (own network `eigen-<name>` shared with Traefik, `<<: *hardening`, Traefik labels with
  `tls` + `certresolver=le`, `mem_limit`, `healthcheck`, `no-new-privileges`) + README entry.
  Pin the current stable release from the upstream releases page (check the major, not just the tag date).
