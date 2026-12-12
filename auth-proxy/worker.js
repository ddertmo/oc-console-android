// OC Console auth proxy (Cloudflare Worker, free tier).
//
// Why this exists: GitHub requires the GitHub App client secret to exchange
// an authorization code (and to refresh web-flow tokens). A secret must
// never ship in the APK, so this tiny stateless proxy holds it server-side
// and performs only the token exchange / refresh calls for this one app.
//
// It stores nothing and logs nothing sensitive: no codes, verifiers, or
// tokens are logged or persisted. It only ever talks to GitHub's token
// endpoint, only for the fixed redirect URI below, and (when configured)
// pins tokens to a single repository ID.
//
// Required env (set in Cloudflare dashboard, never in git):
//   CLIENT_ID      - GitHub App client ID (public identifier)
//   CLIENT_SECRET  - GitHub App client secret (SECRET type)
//   REDIRECT_URI   - plain text: occonsole://auth
// Optional:
//   REPOSITORY_ID  - plain text: numeric ID of ddertmo/opencode-console

const TOKEN_ENDPOINT = 'https://github.com/login/oauth/access_token';
const RATE_LIMIT_PER_MINUTE = 30;

const buckets = new Map();

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    },
  });
}

function isRateLimited(key) {
  const now = Date.now();
  const cutoff = now - 60_000;
  const hits = (buckets.get(key) || []).filter((t) => t > cutoff);
  hits.push(now);
  buckets.set(key, hits);
  return hits.length > RATE_LIMIT_PER_MINUTE;
}

async function callTokenEndpoint(params) {
  const githubResponse = await fetch(TOKEN_ENDPOINT, {
    method: 'POST',
    headers: {
      Accept: 'application/json',
      'Content-Type': 'application/x-www-form-urlencoded',
    },
    body: new URLSearchParams(params).toString(),
  });
  const text = await githubResponse.text();
  try {
    return jsonResponse(JSON.parse(text), githubResponse.status);
  } catch {
    return jsonResponse({ error: 'token_endpoint_unavailable' }, 502);
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === '/health' && request.method === 'GET') {
      return jsonResponse({ ok: true, service: 'oc-console-auth' });
    }
    if (url.pathname !== '/exchange' && url.pathname !== '/refresh') {
      return jsonResponse({ error: 'not_found' }, 404);
    }
    if (request.method !== 'POST') {
      return jsonResponse({ error: 'method_not_allowed' }, 405);
    }

    const ip = request.headers.get('cf-connecting-ip') || 'unknown';
    if (isRateLimited(`${ip}:${url.pathname}`)) {
      return jsonResponse({ error: 'rate_limited' }, 429);
    }

    if (!env || !env.CLIENT_ID || !env.CLIENT_SECRET || !env.REDIRECT_URI) {
      return jsonResponse({ error: 'server_not_configured' }, 500);
    }

    let body;
    try {
      body = await request.json();
    } catch {
      return jsonResponse({ error: 'invalid_request' }, 400);
    }
    if (!body || typeof body !== 'object') {
      return jsonResponse({ error: 'invalid_request' }, 400);
    }

    if (url.pathname === '/exchange') {
      const code = body.code;
      const verifier = body.code_verifier;
      const redirectUri = body.redirect_uri;
      if (
        typeof code !== 'string' ||
        code.length === 0 ||
        code.length > 4096 ||
        typeof verifier !== 'string' ||
        !/^[A-Za-z0-9\-._~]{43,128}$/.test(verifier) ||
        redirectUri !== env.REDIRECT_URI
      ) {
        return jsonResponse({ error: 'invalid_request' }, 400);
      }

      const params = {
        grant_type: 'authorization_code',
        client_id: env.CLIENT_ID,
        client_secret: env.CLIENT_SECRET,
        code,
        code_verifier: verifier,
        redirect_uri: env.REDIRECT_URI,
      };

      // Pin to the configured repository when set; ignore client-supplied
      // values otherwise beyond basic numeric validation.
      const repositoryId = env.REPOSITORY_ID || body.repository_id;
      if (repositoryId !== undefined && repositoryId !== null && String(repositoryId) !== '') {
        if (!/^\d+$/.test(String(repositoryId))) {
          return jsonResponse({ error: 'invalid_request' }, 400);
        }
        params.repository_id = String(repositoryId);
      }

      return callTokenEndpoint(params);
    }

    // /refresh
    const refreshToken = body.refresh_token;
    if (
      typeof refreshToken !== 'string' ||
      refreshToken.length === 0 ||
      refreshToken.length > 8192
    ) {
      return jsonResponse({ error: 'invalid_request' }, 400);
    }
    return callTokenEndpoint({
      grant_type: 'refresh_token',
      client_id: env.CLIENT_ID,
      client_secret: env.CLIENT_SECRET,
      refresh_token: refreshToken,
    });
  },
};
