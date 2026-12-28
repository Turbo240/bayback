// @ts-nocheck
// BayBack push sender (Supabase Edge Function "bayback-push").
// Sends queued notifications from public.push_outbox using standard Web Push (VAPID + aes128gcm).
// Keys are created here on first run and kept in the database; nobody has to copy them.
// No outside libraries: only the Web Crypto built into Deno.

const SB = Deno.env.get('SUPABASE_URL');
function serverKey() {
  const legacy = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (legacy) return legacy;
  const raw = Deno.env.get('SUPABASE_SECRET_KEYS') || Deno.env.get('SUPABASE_SECRET_KEY') || '';
  try { const o = JSON.parse(raw); return typeof o === 'string' ? o : Object.values(o)[0]; } catch (_) { return raw; }
}
const KEY = typeof Deno !== 'undefined' ? serverKey() : '';
const CONTACT = 'mailto:ztzehaie.cartech@gmail.com';

const enc = new TextEncoder();
const b64u = (buf) => { let s = ''; for (const b of new Uint8Array(buf)) s += String.fromCharCode(b); return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''); };
const unb64u = (s) => { s = s.replace(/-/g, '+').replace(/_/g, '/'); while (s.length % 4) s += '='; const bin = atob(s); const out = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i); return out; };
const concat = (...parts) => { const n = parts.reduce((a, p) => a + p.length, 0), out = new Uint8Array(n); let o = 0; for (const p of parts) { out.set(p, o); o += p.length; } return out; };

async function hkdf(salt, ikm, info, len) {
  const k = await crypto.subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info }, k, len * 8));
}

// RFC 8291 payload encryption (aes128gcm).
export async function encryptPayload(p256dhB64, authB64, payload) {
  const uaPub = unb64u(p256dhB64), auth = unb64u(authB64);
  const uaKey = await crypto.subtle.importKey('raw', uaPub, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const as = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
  const asPub = new Uint8Array(await crypto.subtle.exportKey('raw', as.publicKey));
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey }, as.privateKey, 256));
  const ikm = await hkdf(auth, shared, concat(enc.encode('WebPush: info\0'), uaPub, asPub), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, enc.encode('Content-Encoding: aes128gcm\0'), 16);
  const nonce = await hkdf(salt, ikm, enc.encode('Content-Encoding: nonce\0'), 12);
  const key = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, key, concat(enc.encode(payload), new Uint8Array([2]))));
  const rs = new Uint8Array([0, 0, 16, 0]); // record size 4096
  return concat(salt, rs, new Uint8Array([asPub.length]), asPub, ct);
}

// VAPID: a short signed token that proves the message comes from us.
export async function vapidHeader(endpoint, vapid) {
  const aud = new URL(endpoint).origin;
  const head = b64u(enc.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
  const body = b64u(enc.encode(JSON.stringify({ aud, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: CONTACT })));
  const key = await crypto.subtle.importKey('jwk', vapid.private_jwk, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(head + '.' + body));
  return `vapid t=${head}.${body}.${b64u(sig)}, k=${vapid.public}`;
}

export async function newVapid() {
  const kp = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const pub = b64u(await crypto.subtle.exportKey('raw', kp.publicKey));
  const jwk = await crypto.subtle.exportKey('jwk', kp.privateKey);
  return { public: pub, private_jwk: { kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y, d: jwk.d } };
}

export async function sendOne(row, vapid, fetchFn = fetch) {
  const body = await encryptPayload(row.p256dh, row.auth, JSON.stringify(row.payload));
  const r = await fetchFn(row.endpoint, {
    method: 'POST',
    headers: { 'Content-Encoding': 'aes128gcm', 'Content-Type': 'application/octet-stream', TTL: '86400', Urgency: 'normal', Authorization: await vapidHeader(row.endpoint, vapid) },
    body,
  });
  const text = r.ok ? '' : (await r.text()).slice(0, 200);
  return { id: row.id, ok: r.ok, status: r.status, error: text };
}

async function rpc(fn, args = {}) {
  const r = await fetch(`${SB}/rest/v1/rpc/${fn}`, {
    method: 'POST', headers: { apikey: KEY, 'Content-Type': 'application/json', ...(String(KEY).startsWith('eyJ') ? { Authorization: `Bearer ${KEY}` } : {}) }, body: JSON.stringify(args),
  });
  if (!r.ok) throw new Error(`${fn}: ${r.status} ${await r.text()}`);
  return r.json();
}

async function getVapid() {
  let v = await rpc('bb_get_vapid');
  if (!v || !v.public) { const n = await newVapid(); await rpc('bb_set_vapid', { p_public: n.public, p_private: n.private_jwk }); v = await rpc('bb_get_vapid'); }
  return v;
}

if (typeof Deno !== 'undefined' && Deno.serve) Deno.serve(async () => {
  try {
    const vapid = await getVapid();
    let sent = 0, failed = 0;
    for (let round = 0; round < 5; round++) {
      const rows = await rpc('push_claim', { p_limit: 50 });
      if (!rows || !rows.length) break;
      const results = await Promise.all(rows.map(row => sendOne(row, vapid).catch(e => ({ id: row.id, ok: false, status: 0, error: String(e).slice(0, 200) }))));
      await rpc('push_done', { p_results: results });
      sent += results.filter(x => x.ok).length; failed += results.filter(x => !x.ok).length;
    }
    return new Response(JSON.stringify({ ok: true, sent, failed }), { headers: { 'Content-Type': 'application/json' } });
  } catch (e) {
    return new Response(JSON.stringify({ ok: false, error: String(e) }), { status: 500, headers: { 'Content-Type': 'application/json' } });
  }
});
