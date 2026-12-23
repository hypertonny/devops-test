# Git workflow: commits, branches, pull requests, conflict, release tag

## Branching model

* `main` — always deployable; the state of `main` is what runs on the server.
* `feature/*` — one branch per feature, merged only through a pull request.
* `v1.0` — annotated tag on the verified, deployed `main` commit.

```
o  chore: bootstrap Node/Express app and repository ignores
o  feat(app): add dashboard page that polls /health
o  feat(deploy): add hardened systemd unit and env config template
o  feat(deploy): add nginx reverse proxy with TLS and security headers
o  feat(security): add sshd drop-in for key-only SSH login
o  feat(scripts): add idempotent setup.sh to provision a fresh VM
o  feat(monitoring): add healthcheck.sh for disk, memory, CPU and /health
o  feat(ops): add verification report script and break/fix lab
o  docs: add README, architecture, request flow, troubleshooting and runbook   <-- base
|\
| o  feat(api): add /api/metrics counters and X-Request-Count header           (feature/api-metrics)
|/
o  Merge pull request #1 from feature/api-metrics
|\
| o  feat(logging): log every request as a JSON line to the journal            (feature/request-logging)
| o  merge: bring main into feature/request-logging, keep metrics and logging
|/
o  Merge pull request #2 from feature/request-logging
o  (tag: v1.0)  ...
```

## Commit message convention

`<type>(<scope>): <imperative summary>` — types used: `chore`, `feat`, `fix`, `docs`,
`merge`. One logical change per commit, so `git log` reads like the project history.

## Pull requests

1. **PR #1 — `feature/api-metrics` (clean merge).**
   Adds an in-process request counter, an `X-Request-Count` response header and
   `GET /api/metrics`. Merged on GitHub with "Create a merge commit" → `main` gets the
   merge commit from PR #1.

2. **PR #2 — `feature/request-logging` (conflicting merge).**
   Adds JSON-per-request logging middleware that writes to stdout → journald.
   The branch was cut from the pre-feature base commit, so it does not contain the metrics
   middleware. Both features insert code at the **same anchor** —
   `app.use(express.json());` in `app/server.js` — so Git cannot apply both sides:
   the merge-base version has no middleware between `express.json()` and
   `express.static()`, each branch adds its own block there.

GitHub reports for PR #2:

```
This branch has conflicts that must be resolved
Conflicting files: app/server.js
```

## Conflict resolution (real conflict, not simulated)

```bash
git fetch origin
git checkout main && git merge --ff-only origin/main   # pick up PR #1
git checkout feature/request-logging
git merge main
# Auto-merging app/server.js
# CONFLICT (content): Merge conflict in app/server.js
# Automatic merge failed; fix conflicts and then commit the result.
git status            # "both modified: app/server.js"
```

The file then contains both sides:

```
app.use(express.json());

<<<<<<< HEAD
// --- Feature: structured request logging (feature/request-logging) --------
app.use((req, res, next) => { ...logger... });
=======
// --- Feature: lightweight in-process metrics (feature/api-metrics) --------
const metrics = { requests: 0, startedAt: new Date().toISOString() };
app.use((req, res, next) => { ...metrics... });
>>>>>>> main
app.use(express.static(path.join(__dirname, 'public'), { index: 'index.html' }));
```

**Resolution decision:** both features are wanted and they are independent, so keep both
blocks — metrics first (so every request, including logged ones, is counted), then the
logger. Delete the three marker lines (`<<<<<<<`, `=======`, `>>>>>>>`) and leave:

```js
app.use(express.json());

// --- Feature: lightweight in-process metrics (feature/api-metrics) --------
const metrics = { requests: 0, startedAt: new Date().toISOString() };
app.use((req, res, next) => {
  metrics.requests += 1;
  res.setHeader('X-Request-Count', String(metrics.requests));
  next();
});

// --- Feature: structured request logging (feature/request-logging) --------
app.use((req, res, next) => {
  const started = process.hrtime.bigint();
  res.on('finish', () => {
    const ms = Number(process.hrtime.bigint() - started) / 1e6;
    console.log(JSON.stringify({
      ts: new Date().toISOString(),
      method: req.method,
      path: req.originalUrl,
      status: res.statusCode,
      ms: Number(ms.toFixed(1)),
      ip: req.ip,
    }));
  });
  next();
});
app.use(express.static(path.join(__dirname, 'public'), { index: 'index.html' }));
```

Then verify and finish the merge:

```bash
node --check app/server.js            # must print nothing (syntax valid)
grep -n '<<<<<<<\|=======\|>>>>>>>' app/server.js || echo "no markers left"
git add app/server.js
git commit -m "merge: bring main into feature/request-logging, keep metrics and logging"
git push
```

The PR becomes mergeable; merge it on GitHub, then redeploy `main` and confirm both
features are live:

```bash
curl -s http://127.0.0.1:3000/api/metrics | jq .
curl -s -D- http://127.0.0.1:3000/health -o /dev/null | grep -i x-request-count
sudo journalctl -u bhoomi-web -n 5 --no-pager     # JSON request log lines
```

## Release tag

```bash
git checkout main && git pull
git tag -a v1.0 -m "v1.0: app behind nginx with TLS, SSH hardening, ufw, monitoring and setup automation"
git push origin v1.0
git tag -n
git show --stat v1.0
```

An **annotated** tag is used so the release carries a message and tagger/date, which is
what `git describe` and CI tools expect for a release.

## Things kept out of the repository

`.gitignore` excludes `node_modules/`, `.env`/`app.env`, `*.key`, `*.pem`, log files,
build output, editor/OS junk and scratch directories. The only config committed is the
template `deploy/app.env.example`, which contains no secrets — the real
`/etc/bhoomi-web/app.env` lives only on the server with `0640 root:bhoomi`.
