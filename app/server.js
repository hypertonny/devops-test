'use strict';

/**
 * Bhoomi web app
 * --------------
 * Small Express service meant to run under systemd as an unprivileged user
 * and behind nginx (which terminates TLS and proxies to this process).
 *
 * Configuration comes from environment variables (loaded by systemd from
 * /etc/bhoomi-web/app.env). Nothing is hard-coded here.
 */

const path = require('node:path');
const express = require('express');

const app = express();

// --- Configuration (from environment, see deploy/app.env.example) ----------
const PORT = Number.parseInt(process.env.APP_PORT ?? '3000', 10);
const HOST = process.env.APP_HOST ?? '127.0.0.1';
const APP_NAME = process.env.APP_NAME ?? 'bhoomi-web';
const APP_VERSION = process.env.APP_VERSION ?? '1.0.0';
const APP_ENV = process.env.APP_ENV ?? 'production';
const STARTED_AT = new Date();

app.disable('x-powered-by');
app.set('trust proxy', 'loopback');

app.use(express.json());

<<<<<<< HEAD
// --- Feature: lightweight in-process metrics (feature/api-metrics) --------
const metrics = { requests: 0, startedAt: new Date().toISOString() };
app.use((req, res, next) => {
  metrics.requests += 1;
  res.setHeader('X-Request-Count', String(metrics.requests));
=======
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
>>>>>>> origin/feature/request-logging
  next();
});
app.use(express.static(path.join(__dirname, 'public'), { index: 'index.html' }));

// --- Routes ---------------------------------------------------------------
// Liveness/readiness probe. nginx and scripts/healthcheck.sh hit this.
app.get('/health', (req, res) => {
  res.status(200).json({
    status: 'ok',
    app: APP_NAME,
    version: APP_VERSION,
    env: APP_ENV,
    uptime_seconds: Math.round(process.uptime()),
    started_at: STARTED_AT.toISOString(),
    timestamp: new Date().toISOString(),
  });
});

// Small API endpoint used by the dashboard to show who answered the request.
app.get('/api/info', (req, res) => {
  res.json({
    app: APP_NAME,
    version: APP_VERSION,
    env: APP_ENV,
    node: process.version,
    pid: process.pid,
    timestamp: new Date().toISOString(),
  });
});

// Simple traffic counters, handy for a quick check without a metrics stack.
app.get('/api/metrics', (req, res) => {
  res.json({ requests_total: metrics.requests, started_at: metrics.startedAt, timestamp: new Date().toISOString() });
});

// Everything else -> 404 JSON so monitoring never parses HTML by mistake.
app.use((req, res) => {
  res.status(404).json({ error: 'not_found', path: req.path });
});

// --- Startup --------------------------------------------------------------
const server = app.listen(PORT, HOST, () => {
  console.log(
    `[${APP_NAME}] listening on http://${HOST}:${PORT} (env=${APP_ENV}, version=${APP_VERSION})`
  );
});

function shutdown(signal) {
  console.log(`[${APP_NAME}] received ${signal}, shutting down`);
  server.close(() => process.exit(0));
  // Do not hang forever if connections stay open.
  setTimeout(() => process.exit(0), 5000).unref();
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
