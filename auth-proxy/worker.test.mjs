import test from 'node:test';
import assert from 'node:assert/strict';
import worker from './worker.js';

const env = {
  CLIENT_ID: 'Iv_test_client',
  CLIENT_SECRET: 'test-secret-value',
  REDIRECT_URI: 'occonsole://auth',
  REPOSITORY_ID: '1492942458',
};

const realFetch = globalThis.fetch;

function request(path, body, method = 'POST') {
  return new Request(`https://proxy.test${path}`, {
    method,
    headers: {
      'Content-Type': 'application/json',
      'cf-connecting-ip': '203.0.113.1',
    },
    body: method === 'GET' ? undefined : JSON.stringify(body),
  });
}

function githubStub(capture, payload = { access_token: 'ghu_x', refresh_token: 'ghr_x', expires_in: 28800 }) {
  return async (url, opts) => {
    capture.url = url;
    capture.opts = opts;
    return new Response(JSON.stringify(payload), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  };
}

test.afterEach(() => {
  globalThis.fetch = realFetch;
});

test('health endpoint responds without GitHub configured', async () => {
  const res = await worker.fetch(request('/health', undefined, 'GET'), {});
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.ok, true);
});

test('exchange forwards code, verifier, secret, pinned repository', async () => {
  const capture = {};
  globalThis.fetch = githubStub(capture);

  const res = await worker.fetch(
    request('/exchange', {
      code: 'auth-code-123',
      code_verifier: 'a'.repeat(64),
      redirect_uri: 'occonsole://auth',
      repository_id: '999999', // must be ignored: env pins the repository
    }),
    env,
  );

  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.access_token, 'ghu_x');
  assert.equal(capture.url, 'https://github.com/login/oauth/access_token');
  const params = new URLSearchParams(capture.opts.body);
  assert.equal(params.get('grant_type'), 'authorization_code');
  assert.equal(params.get('client_id'), 'Iv_test_client');
  assert.equal(params.get('client_secret'), 'test-secret-value');
  assert.equal(params.get('code'), 'auth-code-123');
  assert.equal(params.get('code_verifier'), 'a'.repeat(64));
  assert.equal(params.get('redirect_uri'), 'occonsole://auth');
  assert.equal(params.get('repository_id'), '1492942458');
});

test('exchange rejects a foreign redirect_uri without calling GitHub', async () => {
  let called = false;
  globalThis.fetch = async () => {
    called = true;
    return new Response('{}', { status: 200 });
  };

  const res = await worker.fetch(
    request('/exchange', {
      code: 'auth-code-123',
      code_verifier: 'a'.repeat(64),
      redirect_uri: 'https://evil.example/callback',
    }),
    env,
  );

  assert.equal(res.status, 400);
  assert.equal(called, false);
});

test('exchange rejects a malformed PKCE verifier', async () => {
  globalThis.fetch = async () => new Response('{}', { status: 200 });
  const res = await worker.fetch(
    request('/exchange', {
      code: 'auth-code-123',
      code_verifier: 'short',
      redirect_uri: 'occonsole://auth',
    }),
    env,
  );
  assert.equal(res.status, 400);
});

test('refresh forwards refresh grant with secret', async () => {
  const capture = {};
  globalThis.fetch = githubStub(capture, { access_token: 'ghu_new' });

  const res = await worker.fetch(
    request('/refresh', { refresh_token: 'ghr_old' }),
    env,
  );

  assert.equal(res.status, 200);
  const params = new URLSearchParams(capture.opts.body);
  assert.equal(params.get('grant_type'), 'refresh_token');
  assert.equal(params.get('refresh_token'), 'ghr_old');
  assert.equal(params.get('client_secret'), 'test-secret-value');
});

test('missing configuration fails closed without calling GitHub', async () => {
  let called = false;
  globalThis.fetch = async () => {
    called = true;
    return new Response('{}', { status: 200 });
  };

  const res = await worker.fetch(
    request('/refresh', { refresh_token: 'ghr_old' }),
    { CLIENT_ID: 'Iv_only' },
  );
  assert.equal(res.status, 500);
  assert.equal(called, false);
});
