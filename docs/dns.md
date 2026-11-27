# DNS & TLS

## Records

Production uses a wildcard record: `*.eigenstack.<your-domain>` → server IP (A record).

- Wildcard covers all current and future subdomains — `make add-service` needs **no DNS step**.
- Alternative: individual A records per host (`vault.`, `traefik.`, ...) — works, but every new service needs a record.

## Cloudflare proxy: use DNS only

| Mode | Effect |
|---|---|
| **DNS only (grey cloud)** — recommended | Let's Encrypt HTTP-01 works directly; Traefik logs real client IPs → fail2ban bans attackers |
| Proxied (orange cloud) | CF terminates TLS; access logs show Cloudflare IPs → fail2ban would ban CF's proxies, not attackers. Fixing this needs `forwardedHeaders.trustedIPs` + CF real-IP ranges — **not configured** in this stack |

## TLS

- Certificates are issued **automatically per host** on first request: resolver `le` (HTTP-01, ports 80/443 must be public), configured in `traefik/traefik.yml` + `certresolver=le` labels.
- New host = Traefik labels + `<NAME>_HOST` in `.env`. No manual DNS/TLS steps (with wildcard record).
- Local dev: mkcert wildcard via `make setup-local` (`*.eigenstack.local`).

## Verify

```bash
dig +short <host>          # → server IP
curl -sI https://<host> | head -1
openssl s_client -connect <host>:443 -servername <host> 2>/dev/null | openssl x509 -noout -dates
```
