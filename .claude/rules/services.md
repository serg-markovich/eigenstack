---
paths:
  - "docker-compose.yml"
  - "traefik/**"
  - ".env.example"
---

# Adding or changing a service

- New service: start from the template in README §Adding & removing services (own network `eigen-<name>` shared with Traefik, `<<: *hardening`, Traefik labels with
  `tls` + `certresolver=le`, `mem_limit`, `healthcheck`, `no-new-privileges`) + README entry.
  Pin the current stable release from the upstream releases page (check the major, not just the tag date).
