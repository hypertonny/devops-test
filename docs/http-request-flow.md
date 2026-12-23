# How an HTTP request reaches the app

This is the explanation used in the report: what happens between typing
`https://bhoomi.example/health` (or `https://localhost/health`) and getting JSON back.

```
Browser / curl
   │  1. name resolution  ──────────────►  DNS (systemd-resolved 127.0.0.53, /etc/hosts)
   │  2. TCP handshake (SYN/SYN-ACK/ACK) to <ip>:443      [Layer 4]
   │  3. TLS handshake (ClientHello → cert → key exchange) [Layer 5/6]
   │  4. HTTP request  GET /health HTTP/1.1                [Layer 7]
   ▼
ufw (netfilter, Layer 3/4)  allow 443/tcp  ──►  nginx :443
                                              │ TLS terminated here
                                              │ proxy_pass http://127.0.0.1:3000
                                              ▼
                                         systemd → node (uid bhoomi)
                                              │ Express route /health
                                              ▼
                                         JSON response → nginx → TLS → client
```

## Step 1 — Name resolution (DNS)

* The client needs an IP address for the hostname before it can open a socket.
* Resolution order on Linux: `/etc/hosts` first, then the stub resolver
  (`/etc/resolv.conf` → `nameserver 127.0.0.53`, i.e. `systemd-resolved`), which forwards
  to the configured upstream DNS servers.
* For `localhost` the answer is static: `127.0.0.1` (and `::1`) from `/etc/hosts`, so no
  packet leaves the machine. `dig +short localhost A` returns `127.0.0.1`.
* For a real domain, the resolver walks root → TLD (`.com`) → authoritative nameserver and
  caches the `A`/`AAAA` record for its TTL. `dig +short <domain> A` shows the result;
  `getent hosts <domain>` shows the same through the libc resolver.
* Result of this step: an **IP address** (e.g. `10.80.63.23` on the LAN, or the public
  address if the host is internet-facing) and a **port** (`443` for HTTPS, `80` for HTTP).

## Step 2 — Transport: TCP to the IP on port 443 (Layer 4)

* The kernel opens a TCP socket: source `<client-ip>:<ephemeral port>` →
  destination `<server-ip>:443`.
* Three-way handshake: `SYN` → `SYN-ACK` → `ACK`. Each packet carries the IP header
  (source/destination address, protocol = TCP) and the TCP header (source/destination port,
  sequence numbers, flags).
* **Before any TCP handshake completes, the packet traverses the firewall.** Our ufw rules
  are netfilter hooks on `INPUT`: because `443/tcp` is allowed, the SYN reaches nginx's
  listening socket. If a rule denied 443, the client would see a **timeout** rather than a
  connection refused (that exact case is Scenario 2 in `docs/troubleshooting.md`).
* If nothing were listening on 443 (nginx stopped), the kernel would answer with `RST`
  and the client would report **connection refused** (Scenario 4).
* `ss -tlnp` lists exactly the sockets in `LISTEN` state, so it is the ground truth for
  "who owns port 443/80/3000".

## Step 3 — TLS handshake on port 443 (Layer 5/6)

* nginx terminates TLS. `ClientHello` (supported ciphers, SNI hostname) → nginx sends the
  certificate from `/etc/ssl/bhoomi-web/bhoomi.crt` → key exchange → symmetric session
  keys → `Finished`.
* Our certificate is self-signed, so `curl` needs `-k` (or the client needs the cert in its
  trust store) because no public CA signed it. The handshake itself is a normal TLS 1.2/1.3
  handshake; `ssl_protocols TLSv1.2 TLSv1.3;` in the nginx config disables the obsolete ones.
* Everything after this point is inside the encrypted tunnel: the request path, headers,
  cookies and response body are invisible to anyone on the network path.

## Step 4 — HTTP request and reverse proxying (Layer 7)

* The client sends: `GET /health HTTP/1.1`, `Host: localhost`, `User-Agent`, etc.
* nginx matches the `server` block by the `listen` port and `server_name`, then the
  `location` block. For `/health` it takes the dedicated `location = /health`.
* Because nginx is a **reverse proxy**, it does not serve the file itself: it opens (or
  reuses, via `keepalive 16`) a TCP connection to `127.0.0.1:3000` and forwards the request.
  It also adds `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto: https` and
  `Host: $host`, so the app can tell the real client address and scheme. Express is
  configured with `app.set('trust proxy', 'loopback')` so `req.ip` is meaningful.
* The loopback hop (`127.0.0.1`) never leaves the host — the app is not reachable from any
  other machine, which is why `ss` shows `127.0.0.1:3000` rather than `0.0.0.0:3000`.
* Express matches `GET /health` in `app/server.js` and returns
  `200 {"status":"ok","app":"bhoomi-web",...}` with `Content-Type: application/json`.
* The response travels back through the same chain: Node → nginx (adds the security headers
  `Strict-Transport-Security`, `X-Content-Type-Options`, `X-Frame-Options`,
  `Referrer-Policy`) → TLS encryption → TCP → the client.
* Port 80 exists only to answer `301 https://$host$request_uri`, so plaintext requests are
  never served content.

## Mapping to the OSI / TCP-IP model

| Layer | OSI | What happens in this deployment |
|---|---|---|
| 7 Application | HTTP | request line, headers, JSON body; nginx `location` matching, Express routes |
| 6 Presentation | TLS record / encoding | TLS cipher suite, certificate verification, JSON encoding |
| 5 Session | TLS session | session keys, session tickets/cache (`ssl_session_cache shared:SSL:10m`) |
| 4 Transport | TCP | ports 80/443/3000, three-way handshake, `keepalive`, RST vs. timeout semantics |
| 3 Network | IP | source/destination IP, routing, `127.0.0.1` loopback, `ufw`/netfilter filtering |
| 2 Data link | Ethernet/Wi-Fi | frames on `wlp2s0`, ARP for the next hop |
| 1 Physical | radio/copper | the actual link |

## Where each piece of evidence comes from

| Question | Command | Expected |
|---|---|---|
| Does the name resolve? | `dig +short localhost A` | `127.0.0.1` |
| Who is listening on which interface? | `sudo ss -tlnp` | `0.0.0.0:443` nginx, `127.0.0.1:3000` node, `0.0.0.0:22` sshd |
| Is filtering correct? | `sudo ufw status verbose` | deny incoming, allow 22/80/443 only |
| Does the app answer directly? | `curl -s http://127.0.0.1:3000/health` | `{"status":"ok",...}` |
| Does the proxy path work? | `curl -sk https://localhost/health` | same JSON, HTTP/2 200 |
| Is plaintext redirected? | `curl -s -o /dev/null -w '%{http_code}' http://localhost/health` | `301` |
| Is the certificate what we think? | `openssl x509 -in /etc/ssl/bhoomi-web/bhoomi.crt -noout -subject -dates` | CN = hostname, validity dates |
| Do the layers fail the way we expect? | `scripts/troubleshoot-lab.sh` | 502 / timeout / refused as described in `docs/troubleshooting.md` |
