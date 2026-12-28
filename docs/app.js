// BayBack app: sign in, create a shop, front desk, dashboard, program settings.
{
const $ = id => document.getElementById(id);
const { sb, esc, money, fmtD, parseD, localDate, digits, toast, friendly } = Shop;
const DAY = 86400000;
const SEGS = [['Active', '#1c9c4a'], ['Cooling', '#e0a100'], ['At risk', '#e0661b'], ['Lost', '#8a93a2']];

let me = null, isOwner = false, S = null, sel = null, shops = [], shop = null;
const C = new Map();
let recent = [];            // activity from the last 30 days, for the dashboard
const histCache = new Map();

/* ---------- helpers ---------- */
const daysSince = c => Math.floor((Date.now() - new Date(c.last_visit_at || c.joined_at).getTime()) / DAY);
const segOf = c => { const d = daysSince(c); return d <= 60 ? 0 : d <= 120 ? 1 : d <= 240 ? 2 : 3; };
const first = c => (c.name || '').trim().split(/\s+/)[0];
const cardUrl = c => new URL('card.html?t=' + c.card_token, location.href).href;
const shopPhone = () => (S && S.booking_url ? ', book online at ' + S.booking_url : '') + (S && S.phone ? ' or call ' + S.phone : '');
const textDue = c => `Hi ${first(c)}, it's ${S.name}. Your ${c.vehicle || 'vehicle'} is due${c.next_service_note ? ' for ' + c.next_service_note.replace(/^./, m => m.toLowerCase()) : ' for service'}${c.next_service_date ? ' on ' + fmtD(c.next_service_date) : ''}. You have ${c.points} reward points. Reply to book${shopPhone()}.`;
const textBack = c => `Hi ${first(c)}, it's ${S.name}. We haven't seen your ${c.vehicle || 'car'} in a while. You have ${c.points} reward points waiting. Reply to book${shopPhone()}.`;
const SERVICES = ['Oil change','Brakes','Tires','Inspection','Alignment','Battery','Diagnostics','A/C','Engine','Transmission','Other'];
const stampOn = () => !!(S && S.stamp_on);
const isOilStamp = () => stampOn() && svcPicked() === 'Oil change';
const svcPicked = () => (document.querySelector('#svcChips input:checked') || {}).value || '';
let RULES = [], TIERS = [];
const tiersList = () => (TIERS.length ? TIERS : (S ? [{ id: 0, points: S.reward_goal, title: S.reward_text }] : [])).slice().sort((a, b) => a.points - b.points);
const ruleFor = svc => RULES.find(r => r.service === svc);
const addMonths = (n) => { const d = new Date(); d.setMonth(d.getMonth() + Number(n || 3)); return d; };
function renderChips() {
  $('svcChips').innerHTML = SERVICES.map(s => `<label class="${s === 'Oil change' ? 'oil' : ''}"><input type="radio" name="svc" value="${esc(s)}"><span>${esc(s)}</span></label>`).join('');
}
function updateEarnForm() {
  if (!$('svcChips').children.length) renderChips();
  const svc = svcPicked(), oil = isOilStamp();
  $('eAmtLbl').textContent = oil ? 'Invoice total ($, optional)' : 'Invoice total ($)';
  $('eAmt').required = !oil && !!svc;
  $('eBtn').textContent = !svc ? 'Pick a service' : oil ? 'Add oil change stamp' : 'Add points';
  $('eBtn').disabled = !svc;
  const rr = ruleFor(svc);
  $('eHint').textContent = rr && rr.remind && S ? 'Next ' + svc.toLowerCase().replace('tires', 'tire rotation') + ' reminder will be set for ' + fmtD(localDate(addMonths(rr.months))) + '.' : '';
}
$('svcChips').addEventListener('change', updateEarnForm);
const textReward = c => `Hi ${first(c)}, good news from ${S.name}: you've earned ${S.reward_text}! Mention it on your next visit. Your card: ${cardUrl(c)}`;
const textLink = c => `Hi ${first(c)}, here's your ${S.name} rewards card. Save it to your home screen: ${cardUrl(c)}`;
const textReview = c => `Hi ${first(c)}, thanks for choosing ${S.name}! If we took good care of your ${c.vehicle || 'car'}, would you leave us a quick Google review? It really helps a small shop: ${S.review_url}`;
const textBday = c => `Happy birthday ${first(c)}! From all of us at ${S.name}. Stop by this month and we'll take care of you.`;
const smsBtn = (c, body, label = 'Text') => c.phone && c.texts_ok !== false ? `<a class="btn alt" href="${esc(Shop.smsLink(c.phone, body))}">${label}</a>` : '';
function busy(btn, on, text) { if (!btn) return; if (on) { btn.dataset.t = btn.textContent; btn.textContent = text || 'Saving…'; btn.disabled = true; } else { btn.textContent = btn.dataset.t || btn.textContent; btn.disabled = false; } }

/* ---------- routing ---------- */
const VIEWS = ['desk', 'dashboard', 'program', 'campaigns'];
let signupMode = false;
function show(v) {
  ['login', 'newshop', ...VIEWS].forEach(x => $('v-' + x).classList.toggle('on', x === v));
  $('nav').hidden = !shop || !VIEWS.includes(v);
  document.querySelectorAll('nav a').forEach(a => a.getAttribute('href') === '#' + v ? a.setAttribute('aria-current', 'page') : a.removeAttribute('aria-current'));
  if (v === 'dashboard') renderDash();
  if (v === 'campaigns') renderCamp();
}
function setAuthMode(signup) {
  signupMode = signup;
  $('authTitle').textContent = signup ? 'Start your free trial' : 'Sign in';
  $('authSub').textContent = signup ? '14 days free. No card needed. Set up takes about 5 minutes.' : 'For shop owners and staff.';
  $('lBtn').textContent = signup ? 'Create account' : 'Sign in';
  $('lPass').autocomplete = signup ? 'new-password' : 'current-password';
  $('authSwap').innerHTML = signup ? 'Already have an account? <a href="#signin">Sign in</a>' : 'New to BayBack? <a href="#signup">Start your free 14-day trial</a>';
}
function route() {
  const v = location.hash.slice(1);
  if (!me) { setAuthMode(v === 'signup'); return show('login'); }
  if (!shop) return show('newshop');
  show(VIEWS.includes(v) ? v : 'desk');
}
addEventListener('hashchange', route);

/* ---------- auth ---------- */
async function start(session) {
  me = session ? session.user : null;
  $('who').hidden = !me;
  shop = null; S = null; C.clear(); sel = null;
  if (!me) { route(); return; }
  $('whoName').textContent = me.email;
  await loadShops();
}
async function loadShops(pick) {
  const { data, error } = await sb.rpc('my_shops');
  if (error) { toast(friendly(error)); return; }
  shops = data || [];
  let want = pick;
  try { want = want || localStorage.getItem('bbShop'); } catch (_) {}
  shop = shops.find(x => x.id === want) || shops[0] || null;
  $('shopPick').hidden = shops.length < 2;
  $('shopPick').innerHTML = shops.map(x => `<option value="${esc(x.id)}"${shop && x.id === shop.id ? ' selected' : ''}>${esc(x.name)}</option>`).join('');
  if (!shop) { $('trial').hidden = true; route(); return; }
  try { localStorage.setItem('bbShop', shop.id); } catch (_) {}
  isOwner = shop.role === 'owner';
  $('whoName').textContent = me.email + (isOwner ? ' · owner' : '');
  document.querySelectorAll('.owner').forEach(el => el.hidden = !isOwner);
  renderTrial();
  await loadAll();
  route();
}
$('shopPick').addEventListener('change', e => { sel = null; loadShops(e.target.value); });
function renderTrial() {
  const t = $('trial');
  if (!shop || (shop.plan !== 'trial' && shop.active)) { t.hidden = true; return; }
  const left = Math.ceil((new Date(shop.trial_ends_at) - Date.now()) / DAY);
  const pay = [['Starter', Shop.cfgGet('STRIPE_LINK_STARTER')], ['Pro', Shop.cfgGet('STRIPE_LINK_PRO')]].filter(x => x[1]);
  const q = 'client_reference_id=' + encodeURIComponent(shop.id) + '&prefilled_email=' + encodeURIComponent(me.email);
  const btns = isOwner && pay.length ? pay.map(([n, u]) => `<a class="btn red" style="min-height:40px" target="_blank" rel="noopener" href="${esc(u + (u.includes('?') ? '&' : '?') + q)}">Subscribe: ${n}</a>`).join(' ')
    : isOwner ? `<span>Email <b>${esc(Shop.cfgGet('SUPPORT_EMAIL'))}</b> to subscribe.</span>` : '<span>Ask the shop owner to subscribe.</span>';
  t.innerHTML = `<div class="row" style="align-items:center;justify-content:space-between"><span><b>${shop.active ? `Free trial: ${left} day${left === 1 ? '' : 's'} left.` : shop.status === 'past_due' ? 'Payment problem.' : 'Your trial has ended.'}</b>
    ${shop.active ? 'Everything works during the trial.' : 'Customers can still see their cards, but you can\u2019t log points until you subscribe.'}</span>
    <span class="row">${btns}</span></div>`;
  t.hidden = false;
}
$('loginForm').addEventListener('submit', async e => {
  e.preventDefault(); $('lErr').textContent = '';
  const email = $('lEmail').value.trim(), password = $('lPass').value;
  if (signupMode) {
    if (password.length < 8) return $('lErr').textContent = 'Use a password of at least 8 characters.';
    busy($('lBtn'), true, 'Creating account…');
    const { data, error } = await sb.auth.signUp({ email, password, options: { emailRedirectTo: new URL('app.html', location.href).href } });
    busy($('lBtn'), false);
    if (error) return $('lErr').textContent = friendly(error);
    $('lPass').value = '';
    if (!data.session) { location.hash = 'signin'; $('lErr').textContent = ''; toast('Check your email (and your spam folder) and tap the link to confirm.'); $('authSub').textContent = 'We sent a confirmation link to ' + email + '. Tap it, then sign in. Don\'t see it? Check your spam or junk folder and mark it "Not spam".'; }
    return;
  }
  busy($('lBtn'), true, 'Signing in…');
  const { error } = await sb.auth.signInWithPassword({ email, password });
  busy($('lBtn'), false);
  if (error) $('lErr').textContent = friendly(error);
  else $('lPass').value = '';
});
// Create a shop
let slugTouched = false;
const joinUrl = slug => new URL('join.html?s=' + encodeURIComponent(slug), location.href).href;
function slugPrev() { $('cSlugPrev').textContent = $('cSlug').value ? 'Customers will join at ' + joinUrl($('cSlug').value) : ''; }
$('cName').addEventListener('input', () => { if (!slugTouched) { $('cSlug').value = Shop.slugify($('cName').value); slugPrev(); } });
$('cSlug').addEventListener('input', () => { slugTouched = true; const v = Shop.slugify($('cSlug').value); if (v !== $('cSlug').value.replace(/-$/, '')) $('cSlug').value = v; slugPrev(); });
$('shopForm').addEventListener('submit', async e => {
  e.preventDefault(); $('cErr').textContent = '';
  const slug = Shop.slugify($('cSlug').value);
  if (slug.length < 3) return $('cErr').textContent = 'Pick a link name of at least 3 letters or numbers.';
  busy($('cBtn'), true, 'Creating…');
  const { data, error } = await sb.rpc('create_shop', { p_name: $('cName').value.trim(), p_slug: slug, p_phone: $('cPhone').value.trim() });
  busy($('cBtn'), false);
  if (error) return $('cErr').textContent = friendly(error);
  location.hash = 'program';
  await loadShops(data.id);
  toast('Your shop is ready. Set your rewards, then print your poster.');
});
$('recheck').addEventListener('click', e => { e.preventDefault(); loadShops(); });
$('signOut').addEventListener('click', async () => { C.clear(); sel = null; location.hash = ''; await sb.auth.signOut(); });

/* ---------- data ---------- */
async function loadAll() {
  const since = new Date(Date.now() - 30 * DAY).toISOString();
  const [cs, st, ac, rl, tr] = await Promise.all([
    sb.from('customers').select('*').eq('shop_id', shop.id).order('last_visit_at', { ascending: false }).limit(5000),
    sb.from('shops').select('*').eq('id', shop.id).single(),
    sb.from('activity').select('customer_id,kind,points,amount,created_at').eq('shop_id', shop.id).gte('created_at', since).limit(5000),
    sb.from('service_rules').select('*').eq('shop_id', shop.id),
    sb.from('reward_tiers').select('*').eq('shop_id', shop.id).order('points', { ascending: true })
  ]);
  if (cs.error) toast(friendly(cs.error));
  C.clear(); (cs.data || []).forEach(c => C.set(c.id, c));
  S = st.data || S; recent = ac.data || []; RULES = (rl && rl.data) || []; TIERS = (tr && tr.data) || [];
  histCache.clear();
  applySettings(); loadDesign(); renderList(); renderDetail(); renderGetStarted(); if (location.hash === '#dashboard') renderDash();
  if (isOwner) loadTeam();
}
function upsert(c) { C.set(c.id, c); histCache.delete(c.id); renderList(); renderDetail(); renderGetStarted(); }
async function rpc(name, args, btn) {
  busy(btn, true);
  const { data, error } = await sb.rpc(name, args);
  busy(btn, false);
  if (error) { toast(friendly(error)); if (/subscription_inactive/.test(error.message)) loadShops(shop.id); return null; }
  return data;
}
document.addEventListener('visibilitychange', () => { if (!document.hidden && me && shop) loadAll(); });

/* ---------- front desk ---------- */
function renderList() {
  const q = $('q').value.trim().toLowerCase(), qd = digits(q);
  const rows = [...C.values()].filter(c => !q || [c.name, c.vehicle, c.code, c.email].join(' ').toLowerCase().includes(q) || (qd.length >= 3 && (c.phone_digits || '').includes(qd)));
  $('list').innerHTML = rows.length ? rows.slice(0, 80).map(c => `<li><button type="button" data-id="${esc(c.id)}" aria-pressed="${c.id === sel}">
      <b>${esc(c.name)}</b><span class="pts">${c.points}</span>
      <span class="muted small">${esc(c.vehicle || 'No vehicle')} · ${esc(c.code)}</span></button></li>`).join('')
    : `<li class="empty">${C.size ? 'No match. Add them as a new customer below.' : 'No customers yet. Add the first one below, or have customers scan your counter poster.'}</li>`;
}
async function renderDetail() {
  const c = C.get(sel);
  $('dEmpty').hidden = !!c; $('dBody').hidden = !c;
  if (!c || !S) return;
  const tl0 = tiersList(), tgt = (tl0.find(t => t.points > c.points) || tl0[tl0.length - 1] || { points: S.reward_goal }).points;
  const pct = Math.min(100, c.points / tgt * 100), seg = SEGS[segOf(c)];
  $('dInfo').innerHTML = `<div class="row" style="justify-content:space-between;align-items:start">
      <div><h2>${esc(c.name)}</h2><div class="muted">${esc(c.vehicle || 'No vehicle')}${c.mileage ? ' · ' + Number(c.mileage).toLocaleString() + ' mi' : ''}</div>
      <div class="muted small">${esc(c.phone || 'No phone')}${c.email ? ' · ' + esc(c.email) : ''} · Card ${esc(c.code)}</div></div>
      <span class="chip" style="background:${seg[1]};color:#fff">${seg[0]}</span></div>
    <div style="margin-top:14px" class="big">${c.points}<span style="font-size:22px;color:var(--soft)"> pts</span></div>
    <div class="meter"><i style="width:${pct}%"></i></div>
    <div class="muted small">${c.visits} visits · ${money(c.spent)} spent · last visit ${fmtD(c.last_visit_at)}${c.next_service_date ? ' · next service ' + esc(fmtD(c.next_service_date)) : ''}</div>`;
  const tl = tiersList(), next = tl.find(t => t.points > c.points), canUse = tl.filter(t => t.points <= c.points);
  $('rInfo').textContent = (canUse.length ? `Can use now: ${canUse.map(t => t.title).join(', ')}. ` : '') + (next ? `${(next.points - c.points).toLocaleString()} more points to ${next.title}.` : '');
  $('tierBtns').innerHTML = tl.map(t => `<button type="button" class="${t.points <= c.points ? 'red' : 'alt'}" data-tier="${esc(t.id)}" ${t.points <= c.points ? '' : 'disabled'}>
      <span>Redeem: ${esc(t.title)}</span><small>${Number(t.points).toLocaleString()} points</small></button>`).join('');
  loadOffers(c);
  $('stBox').hidden = !stampOn();
  if (stampOn()) {
    const st = c.stamps || 0, full = st >= S.stamp_goal;
    $('stRow').innerHTML = Shop.stampsHTML(st, S.stamp_goal, 'big');
    $('stInfo').textContent = full ? `${S.stamp_reward} ready (${st} stamps).` : `${st} of ${S.stamp_goal} oil changes · ${S.stamp_goal - st} more to ${S.stamp_reward.replace(/^./, m => m.toLowerCase())}.`;
    $('stampBtn').hidden = !full; $('stampBtn').textContent = 'Use: ' + S.stamp_reward;
  }
  const sl = $('sendLink');
  if (c.phone) { sl.href = Shop.smsLink(c.phone, textLink(c)); sl.hidden = false; } else sl.hidden = true;
  const ar = $('askReview');
  if (c.phone && S.review_url && c.texts_ok !== false) { ar.href = Shop.smsLink(c.phone, textReview(c)); ar.hidden = false; } else ar.hidden = true;
  let h = histCache.get(c.id);
  if (!h) {
    $('dHist').innerHTML = '<li class="muted">Loading…</li>';
    const r = await sb.from('activity').select('*').eq('customer_id', c.id).order('created_at', { ascending: false }).limit(30);
    h = r.data || []; histCache.set(c.id, h);
    if (sel !== c.id) return;
  }
  $('dHist').innerHTML = h.map(x => `<li><span>${esc(x.service && x.kind !== 'redeem' && x.note !== x.service ? x.service + ': ' + x.note : (x.note || x.kind))}<br><span class="muted small">${fmtD(x.created_at)}${x.amount ? ' · ' + money(x.amount) : ''}</span></span>
      ${x.stamps ? `<span class="${x.stamps > 0 ? 'plus' : 'minus'}">${x.stamps > 0 ? '+1 stamp' : x.stamps + ' stamps'}</span>` : `<span class="${x.points >= 0 ? 'plus' : 'minus'}">${x.points > 0 ? '+' : ''}${x.points}</span>`}</li>`).join('') || '<li class="muted">Nothing yet.</li>';
}
function select(id) {
  sel = id; const c = C.get(id);
  if (c) {
    $('sDate').value = c.next_service_date || ''; $('sNote').value = c.next_service_note || '';
    $('eAmt').value = ''; $('eNote').value = ''; $('eMiles').value = ''; renderChips(); updateEarnForm();
    $('xEmails').checked = c.emails_ok !== false;
    $('xName').value = c.name; $('xPhone').value = c.phone; $('xEmail').value = c.email; $('xCar')._setVehicle ? $('xCar')._setVehicle(c.vehicle) : ($('xCar').value = c.vehicle);
    $('xMiles').value = c.mileage ?? ''; $('xTexts').checked = c.texts_ok !== false;
    $('editBox').open = false; $('adjBox').open = false;
  }
  renderList(); renderDetail();
  if (innerWidth < 860) $('detail').scrollIntoView({ behavior: 'smooth', block: 'start' });
}
$('q').addEventListener('input', renderList);
$('q').addEventListener('keydown', e => {
  if (e.key !== 'Enter') return;
  const code = $('q').value.trim().toUpperCase(); const hit = [...C.values()].find(c => c.code === code);
  if (hit) select(hit.id);
});
$('list').addEventListener('click', e => { const b = e.target.closest('button[data-id]'); if (b) select(b.dataset.id); });

$('newForm').addEventListener('submit', async e => {
  e.preventDefault(); $('nErr').textContent = '';
  const btn = e.submitter;
  busy(btn, true);
  const { data, error } = await sb.rpc('staff_add_customer', { p_shop: shop.id, p_name: $('nName').value, p_phone: $('nPhone').value, p_email: $('nEmail').value,
    p_vehicle: $('nCar').value, p_mileage: $('nMiles').value ? Number($('nMiles').value) : null, p_birthday: $('nBday').value || null });
  busy(btn, false);
  if (error) { $('nErr').textContent = friendly(error); return; }
  recent.push({ customer_id: data.id, kind: 'join', points: data.points, created_at: new Date().toISOString() });
  e.target.reset(); $('newBox').open = false; upsert(data); select(data.id);
  toast(`Card ${data.code} created. Tap "Text card link" to send it.`);
});
$('earnForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const svc = svcPicked(); if (!svc) return toast('Pick the service that was done');
  const amt = $('eAmt').value ? Number($('eAmt').value) : null;
  if (!isOilStamp() && !(amt > 0)) { $('eAmt').focus(); return toast('Enter the invoice total to add points'); }
  const before = c.points, beforeSt = c.stamps || 0;
  const n = await rpc('add_service', { p_customer: c.id, p_service: svc, p_amount: amt, p_note: $('eNote').value, p_mileage: $('eMiles').value ? Number($('eMiles').value) : null }, $('eBtn'));
  if (!n) return;
  recent.push({ customer_id: c.id, kind: 'earn', points: n.points - before, amount: amt, created_at: new Date().toISOString() });
  upsert(n); $('eAmt').value = ''; $('eNote').value = ''; $('eMiles').value = ''; renderChips(); updateEarnForm();
  if ((n.stamps || 0) > beforeSt) toast(`Oil change stamp ${Math.min(n.stamps, S.stamp_goal)} of ${S.stamp_goal} for ${first(n)}` + (n.stamps >= S.stamp_goal && beforeSt < S.stamp_goal ? ' · free oil change unlocked!' : ''));
  else toast(`+${n.points - before} points for ${first(n)}` + (n.points >= S.reward_goal && before < S.reward_goal ? ' · reward unlocked!' : ''));
});
$('svcForm').addEventListener('click', e => {
  const p = e.target.dataset.plus; if (!p) return;
  const d = new Date(); d.setDate(d.getDate() + Number(p)); $('sDate').value = localDate(d);
});
$('svcForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const btn = e.submitter; busy(btn, true);
  const { data, error } = await sb.from('customers').update({ next_service_date: $('sDate').value || null, next_service_note: $('sNote').value.trim() }).eq('id', c.id).select().single();
  busy(btn, false);
  if (error) return toast(friendly(error));
  upsert(data); toast('Next service saved');
});
$('tierBtns').addEventListener('click', async e => {
  const b = e.target.closest('button[data-tier]'); const c = C.get(sel); if (!b || !c) return;
  const t = tiersList().find(x => String(x.id) === b.dataset.tier); if (!t) return;
  if (b.dataset.armed !== '1') { b.dataset.armed = '1'; b.querySelector('span').textContent = 'Tap again to use ' + t.title; setTimeout(() => { if (b.isConnected) { b.dataset.armed = ''; b.querySelector('span').textContent = 'Redeem: ' + t.title; } }, 4000); return; }
  const n = await rpc('redeem_tier', { p_customer: c.id, p_tier: t.id }, b);
  if (n) { upsert(n); toast('Redeemed: ' + t.title); }
});
$('stampBtn').addEventListener('click', async () => {
  const c = C.get(sel); if (!c) return;
  const n = await rpc('redeem_stamps', { p_customer: c.id }, $('stampBtn'));
  if (n) { upsert(n); toast('Redeemed: ' + S.stamp_reward); }
});
$('editForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const btn = e.submitter; busy(btn, true);
  const { data, error } = await sb.from('customers').update({ name: $('xName').value.trim(), phone: $('xPhone').value.trim(), email: $('xEmail').value.trim(),
    vehicle: $('xCar').value.trim(), mileage: $('xMiles').value ? Number($('xMiles').value) : null, texts_ok: $('xTexts').checked, emails_ok: $('xEmails').checked }).eq('id', c.id).select().single();
  busy(btn, false);
  if (error) return toast(/duplicate|unique/i.test(error.message) ? 'Another customer already has that phone number.' : friendly(error));
  upsert(data); $('editBox').open = false; toast('Saved');
});
$('adjForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const n = await rpc('adjust_points', { p_customer: c.id, p_points: Math.round(Number($('aPts').value)), p_note: $('aNote').value }, e.submitter);
  if (n) { upsert(n); e.target.reset(); toast('Points corrected'); }
});
let delArm = 0;
$('delBtn').addEventListener('click', async () => {
  const c = C.get(sel); if (!c) return;
  if (Date.now() - delArm > 4000) { delArm = Date.now(); $('delBtn').textContent = 'Tap again to delete ' + first(c); setTimeout(() => $('delBtn').textContent = 'Delete customer', 4000); return; }
  delArm = 0; $('delBtn').textContent = 'Delete customer';
  const { error } = await sb.from('customers').delete().eq('id', c.id);
  if (error) return toast(friendly(error));
  C.delete(c.id); sel = null; renderList(); renderDetail(); toast('Customer deleted');
});

/* ---------- card scanner ---------- */
let stream = null, scanning = false;
const canvas = document.createElement('canvas'), ctx = canvas.getContext('2d', { willReadFrequently: true });
$('scanBtn').addEventListener('click', async () => {
  if (!navigator.mediaDevices?.getUserMedia || typeof jsQR !== 'function') return toast('This browser can\u2019t use the camera. Type the card code instead.');
  try { stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' }, audio: false }); }
  catch (_) { return toast('Camera blocked. Allow camera access for this site, or type the card code.'); }
  const v = $('video'); v.srcObject = stream; await v.play().catch(() => {});
  $('scanner').classList.add('on'); scanning = true; requestAnimationFrame(tick);
});
function stopScan() { scanning = false; $('scanner').classList.remove('on'); stream?.getTracks().forEach(t => t.stop()); stream = null; }
$('scanClose').addEventListener('click', stopScan);
addEventListener('keydown', e => { if (e.key === 'Escape' && scanning) stopScan(); });
function tick() {
  if (!scanning) return;
  const v = $('video');
  if (v.readyState >= 2 && v.videoWidth) {
    const w = 480, h = Math.round(v.videoHeight / v.videoWidth * w);
    canvas.width = w; canvas.height = h; ctx.drawImage(v, 0, 0, w, h);
    const r = jsQR(ctx.getImageData(0, 0, w, h).data, w, h, { inversionAttempts: 'dontInvert' });
    if (r && r.data) {
      const code = r.data.trim().toUpperCase(), hit = [...C.values()].find(c => c.code === code);
      if (hit) { stopScan(); location.hash = 'desk'; $('q').value = ''; select(hit.id); toast('Found ' + hit.name); return; }
      $('scanMsg').textContent = 'That QR code isn\u2019t one of our cards (' + r.data.slice(0, 40) + ').';
    }
  }
  setTimeout(() => requestAnimationFrame(tick), 120);
}

/* ---------- dashboard ---------- */
function renderDash() {
  if (!S) return;
  const all = [...C.values()], counts = [0, 0, 0, 0];
  all.forEach(c => counts[segOf(c)]++);
  const earn = recent.filter(a => a.kind === 'earn');
  const rev = earn.reduce((s, a) => s + Number(a.amount || 0), 0);
  const joins = recent.filter(a => a.kind === 'join').length;
  const today = parseD(localDate()).getTime();
  const due = all.filter(c => c.next_service_date).map(c => ({ c, d: Math.round((parseD(c.next_service_date).getTime() - today) / DAY) })).filter(x => x.d <= 30).sort((a, b) => a.d - b.d);
  const pctActive = Math.round(counts[0] / Math.max(1, all.length) * 100);
  $('dashHead').textContent = all.length ? `${pctActive}% of your ${all.length} members came in within 60 days` : 'Dashboard';
  $('stats').innerHTML = [[all.length, 'members'], [joins, 'new members, 30 days'], [earn.length, 'jobs logged, 30 days'], [money(rev).replace(/\.\d\d$/, ''), 'logged, 30 days'], [due.length, 'services due soon']]
    .map(([n, l]) => `<div class="stat"><b>${esc(n)}</b><span class="muted">${l}</span></div>`).join('');
  const max = Math.max(1, ...counts);
  $('segs').innerHTML = SEGS.map(([n, col], i) => `<div class="seg"><span>${n}</span><span class="bar"><i style="width:${counts[i] / max * 100}%;background:${col}"></i></span><b>${counts[i]}</b></div>`).join('');
  const risk = all.filter(c => segOf(c) >= 2).sort((a, b) => b.spent - a.spent).slice(0, 8);
  const li = (c, sub, btns) => `<li><span><b>${esc(c.name)}</b><br><span class="muted small">${sub}</span></span><span class="btns">${btns}<button class="alt" data-open="${esc(c.id)}">Open</button></span></li>`;
  $('risk').innerHTML = risk.map(c => li(c, `${daysSince(c)} days away · ${money(c.spent)} lifetime`, smsBtn(c, textBack(c)))).join('') || '<li class="muted">Nobody at risk right now.</li>';
  $('due').innerHTML = due.map(({ c, d }) => li(c, `<span class="chip"${d < 0 ? ' style="background:var(--red);color:#fff"' : ''}>${d < 0 ? -d + ' days overdue' : d === 0 ? 'today' : 'in ' + d + ' days'}</span> ${esc(c.next_service_note || 'Service')}`, smsBtn(c, textDue(c)))).join('') || '<li class="muted">No services due in the next 30 days.</li>';
  const readyPts = all.filter(c => c.points >= S.reward_goal).map(c => li(c, `${c.points} points`, smsBtn(c, textReward(c))));
  const readySt = stampOn() ? all.filter(c => (c.stamps || 0) >= S.stamp_goal).map(c => li(c, `${esc(S.stamp_reward)} ready`, smsBtn(c, `Hi ${first(c)}, good news from ${S.name}: your next oil change is on us (${S.stamp_reward})! Your card: ${cardUrl(c)}`))) : [];
  $('ready').innerHTML = readyPts.concat(readySt).join('') || '<li class="muted">No unclaimed rewards.</li>';
  const weekAgo = Date.now() - 7 * DAY, seen = new Set();
  const revs = recent.filter(a => a.kind === 'earn' && new Date(a.created_at).getTime() >= weekAgo).sort((a, b) => new Date(b.created_at) - new Date(a.created_at))
    .map(a => C.get(a.customer_id)).filter(c => c && !seen.has(c.id) && seen.add(c.id));
  if (!S.review_url) { $('reviewHint').innerHTML = 'Add your Google review link in <a href="#program">Program</a> to send review requests in one tap.'; $('reviews').innerHTML = ''; }
  else { $('reviewHint').textContent = 'Customers who came in during the last 7 days.'; $('reviews').innerHTML = revs.slice(0, 10).map(c => li(c, `last visit ${fmtD(c.last_visit_at)}`, smsBtn(c, textReview(c), 'Ask'))).join('') || '<li class="muted">No visits in the last 7 days.</li>'; }
  const m = new Date().getMonth();
  $('bdays').innerHTML = all.filter(c => c.birthday && parseD(c.birthday).getMonth() === m).sort((a, b) => parseD(a.birthday).getDate() - parseD(b.birthday).getDate())
    .map(c => li(c, fmtD(c.birthday).replace(/,? \d{4}$/, ''), smsBtn(c, textBday(c)))).join('') || '<li class="muted">No birthdays on file this month.</li>';
}
$('v-dashboard').addEventListener('click', e => { const b = e.target.closest('[data-open]'); if (b) { location.hash = 'desk'; select(b.dataset.open); } });

/* ---------- program & team ---------- */
function applySettings() {
  if (!S) return;
  $('shopName').textContent = S.name;
  document.title = S.name + ' · BayBack';
  window.__bbShop = S.id;
  $('joinLink').textContent = joinUrl(S.slug);
  const fe = Shop.cfgGet('SUPPORT_EMAIL');
  $('feedbackLink').href = 'mailto:' + fe + '?subject=' + encodeURIComponent('BayBack feedback from ' + S.name);
  $('feedbackEmail').textContent = fe;
  $('posterLink').href = 'poster.html?s=' + encodeURIComponent(S.slug);
  const map = { pReview: 'review_url', pShop: 'name', pPrefix: 'code_prefix', pRate: 'points_per_dollar', pBonus: 'signup_bonus', pPhone: 'phone', pAddr: 'address', pBook: 'booking_url' };
  for (const id in map) { if (document.activeElement !== $(id)) $(id).value = S[map[id]] ?? ''; $(id).disabled = !isOwner; }
  $('pBtn').hidden = !isOwner;
  $('findOnMaps').href = Extras.mapsLink(S.name, S.address);
  $('copyJoin').onclick = async () => { try { await navigator.clipboard.writeText(joinUrl(S.slug)); toast('Link copied'); } catch (_) { toast(joinUrl(S.slug)); } };
  if (document.activeElement?.closest?.('#oilForm') == null) {
    $('oStamp').checked = !!S.stamp_on; $('oGoal').value = S.stamp_goal ?? 5; $('oReward').value = S.stamp_reward || 'Free oil change';
    $('oRemind').checked = !!S.reminders_on; $('oOffer').value = S.reminder_offer || '';
    renderRules();
    if (!document.activeElement?.closest?.('#tiers')) renderTiers();
  }
  $('oilForm').querySelectorAll('input').forEach(i => i.disabled = !isOwner); $('oBtn').hidden = !isOwner; $('oTest').hidden = !isOwner;
  updateEarnForm();
  $('progNote').textContent = isOwner ? 'How points work at your shop. Changes show on every card right away.' : 'Only the owner can change the program.';
}
$('progForm').addEventListener('submit', async e => {
  e.preventDefault(); const btn = $('pBtn');
  if ($('pReview').value.trim() && !Extras.safeHttps($('pReview').value.trim())) return toast('The review link should start with https://');
  if ($('pBook').value.trim() && !Extras.safeHttps($('pBook').value.trim())) return toast('The booking link should start with https://');
  const tierRows = readTiers(); if (!tierRows) return;
  busy(btn, true);
  const { data, error } = await sb.from('shops').update({
    name: $('pShop').value.trim(), code_prefix: ($('pPrefix').value.trim().toUpperCase() || 'BB'), points_per_dollar: Number($('pRate').value),
    signup_bonus: Math.round(Number($('pBonus').value)), phone: $('pPhone').value.trim(), address: $('pAddr').value.trim(), review_url: Extras.safeHttps($('pReview').value.trim()), booking_url: Extras.safeHttps($('pBook').value.trim())
  }).eq('id', shop.id).select().single();
  if (error) { busy(btn, false); return toast(friendly(error)); }
  try { await saveTiers(tierRows); } catch (err) { busy(btn, false); return toast(friendly(err)); }
  const fresh = await sb.from('shops').select('*').eq('id', shop.id).single();
  busy(btn, false);
  S = fresh.data || data; shop.name = S.name; applySettings(); renderDetail(); renderGetStarted(); toast('Program saved');
});
function renderTiers() {
  const tl = tiersList();
  $('tiers').innerHTML = tl.map(t => tierRow(t)).join('');
  $('addTier').hidden = !isOwner;
}
const tierRow = t => `<div class="tier" data-id="${esc(t.id || '')}">
    <input class="tPts" type="number" min="1" step="1" value="${esc(t.points || '')}" placeholder="Points" aria-label="Points" ${isOwner ? '' : 'disabled'}>
    <input class="tTitle" maxlength="80" value="${esc(t.title || '')}" placeholder="Reward, e.g. Free oil change" aria-label="Reward" ${isOwner ? '' : 'disabled'}>
    ${isOwner ? '<button type="button" class="alt tDel" aria-label="Remove this reward">✕</button>' : ''}</div>`;
$('addTier').addEventListener('click', () => { $('tiers').insertAdjacentHTML('beforeend', tierRow({})); $('tiers').lastElementChild.querySelector('.tPts').focus(); });
$('tiers').addEventListener('click', e => {
  if (!e.target.classList.contains('tDel')) return;
  if ($('tiers').children.length <= 1) return toast('Keep at least one reward');
  e.target.closest('.tier').remove();
});
function readTiers() {
  const rows = [...document.querySelectorAll('#tiers .tier')].map(el => ({ id: el.dataset.id ? Number(el.dataset.id) : null, points: Math.round(Number(el.querySelector('.tPts').value)), title: el.querySelector('.tTitle').value.trim() }))
    .filter(r => r.points || r.title);
  if (!rows.length) { toast('Add at least one reward'); return null; }
  if (rows.some(r => !(r.points >= 1) || !r.title)) { toast('Each reward needs points and a description'); return null; }
  return rows;
}
async function saveTiers(rows) {
  const keep = new Set(rows.filter(r => r.id).map(r => r.id));
  for (const r of rows) {
    if (!r.id) { const { error } = await sb.from('reward_tiers').insert({ shop_id: shop.id, points: r.points, title: r.title }); if (error) throw error; continue; }
    const old = TIERS.find(t => t.id === r.id);
    if (old && old.points === r.points && old.title === r.title) continue;
    const { error } = await sb.from('reward_tiers').update({ points: r.points, title: r.title }).eq('id', r.id); if (error) throw error;
  }
  for (const t of TIERS) if (t.id && !keep.has(t.id)) { const { error } = await sb.from('reward_tiers').delete().eq('id', t.id); if (error) throw error; }
  const { data } = await sb.from('reward_tiers').select('*').eq('shop_id', shop.id).order('points', { ascending: true });
  TIERS = data || TIERS;
}
const RULE_ORDER = ['Oil change','Inspection','Tires','Brakes','Alignment','Battery','A/C','Transmission'];
const RULE_NAME = { 'Tires': 'Tire rotation', 'Brakes': 'Brake check', 'Alignment': 'Alignment check', 'Battery': 'Battery check', 'A/C': 'A/C service', 'Transmission': 'Transmission service' };
function renderRules() {
  const rows = RULE_ORDER.map(s => ruleFor(s) || { service: s, remind: false, months: 6, message: '' });
  $('rules').innerHTML = rows.map(r => `<div class="rule${r.remind ? '' : ' off'}" data-svc="${esc(r.service)}">
      <label class="rname"><input type="checkbox" class="rOn" ${r.remind ? 'checked' : ''} ${isOwner ? '' : 'disabled'}> ${esc(RULE_NAME[r.service] || r.service)}</label>
      <label class="rmon">every <input type="number" class="rMonths" min="1" max="60" step="1" value="${esc(r.months)}" ${isOwner ? '' : 'disabled'}> months</label>
      <label class="rmsg"><input class="rMsg" maxlength="200" placeholder="Custom message (optional)" value="${esc(r.message || '')}" ${isOwner ? '' : 'disabled'}></label></div>`).join('');
  $('oTestSvc').innerHTML = RULE_ORDER.map(s => `<option value="${esc(s)}">${esc(RULE_NAME[s] || s)}</option>`).join('');
}
$('rules').addEventListener('change', e => { if (e.target.classList.contains('rOn')) e.target.closest('.rule').classList.toggle('off', !e.target.checked); });
async function saveRules() {
  const out = [];
  for (const el of document.querySelectorAll('#rules .rule')) {
    const v = { remind: el.querySelector('.rOn').checked, months: Math.min(60, Math.max(1, Math.round(Number(el.querySelector('.rMonths').value) || 6))), message: el.querySelector('.rMsg').value.trim().slice(0, 200) };
    const old = ruleFor(el.dataset.svc);
    if (old && old.remind === v.remind && old.months === v.months && (old.message || '') === v.message) { out.push(old); continue; }
    const { data, error } = await sb.from('service_rules').update(v).eq('shop_id', shop.id).eq('service', el.dataset.svc).select().single();
    if (error) throw error;
    out.push(data);
  }
  RULES = out;
}
$('oilForm').addEventListener('submit', async e => {
  e.preventDefault(); const btn = $('oBtn'); busy(btn, true);
  const { data, error } = await sb.from('shops').update({
    stamp_on: $('oStamp').checked, stamp_goal: Math.round(Number($('oGoal').value) || 5), stamp_reward: $('oReward').value.trim() || 'Free oil change',
    reminders_on: $('oRemind').checked, reminder_offer: $('oOffer').value.trim()
  }).eq('id', shop.id).select().single();
  if (error) { busy(btn, false); return toast(friendly(error)); }
  try { await saveRules(); } catch (err) { busy(btn, false); return toast(friendly(err)); }
  busy(btn, false);
  S = data; applySettings(); renderDetail(); updateEarnForm(); toast(data.reminders_on ? 'Saved. Reminders are on.' : 'Saved');
});
$('oTest').addEventListener('click', async () => {
  const to = await rpc('send_test_reminder', { p_shop: shop.id, p_service: $('oTestSvc').value || 'Oil change' }, $('oTest'));
  if (to) { $('oMsg').textContent = 'Sent to ' + to + '. Check spam too.'; toast('Sample sent to ' + to); }
});
async function loadTeam() {
  const { data } = await sb.from('members').select('*').eq('shop_id', shop.id).order('created_at');
  $('team').innerHTML = (data || []).map(s => `<li><span><b>${esc(s.name || s.email)}</b><br><span class="muted small">${s.name ? esc(s.email) + ' · ' : ''}${s.role === 'owner' ? 'owner' : 'staff'}</span></span>
    ${s.user_id === me.id ? '' : `<button class="alt" data-rm="${esc(s.user_id)}">Remove</button>`}</li>`).join('');
}
$('teamForm').addEventListener('submit', async e => {
  e.preventDefault();
  busy(e.submitter, true);
  const { error } = await sb.rpc('add_staff', { p_shop: shop.id, p_email: $('tEmail').value, p_name: $('tName').value });
  busy(e.submitter, false);
  if (error) return toast(friendly(error));
  e.target.reset(); toast('Added to team'); loadTeam();
});
$('team').addEventListener('click', async e => {
  const id = e.target.dataset.rm; if (!id) return;
  const { error } = await sb.from('members').delete().eq('shop_id', shop.id).eq('user_id', id);
  if (error) toast(friendly(error)); else { toast('Removed from team'); loadTeam(); }
});



/* ---------- card design (owners) ---------- */
const SWATCHES = ['#d7262b', '#b3121f', '#e8590c', '#f2b705', '#1f7a3a', '#0b6e99', '#1d4f91', '#3b2d83', '#16181d', '#4b5563'];
let D = null, designDirty = false;
function loadDesign(force) {
  if (!S || (designDirty && !force)) return;
  D = { theme: S.card_theme || 'classic', color: S.card_color || '#d7262b', logo: S.logo_url || '', blob: null, preview: '' };
  designDirty = false; renderDesign();
}
function renderDesign() {
  if (!D || !S) return;
  const logo = D.preview || D.logo;
  $('logoBox').innerHTML = logo ? `<img src="${esc(logo)}" alt="Logo">` : 'No logo';
  $('logoRemove').hidden = !logo; $('logoPick').textContent = logo ? 'Change logo' : 'Upload logo';
  $('themes').innerHTML = Shop.THEMES.map(([id, name, sub]) => `<label><input type="radio" name="cardTheme" value="${id}"${id === D.theme ? ' checked' : ''}>
    <span class="sw lcard t-${id}${id === 'steel' || (id !== 'carbon' && lumLight(D.color)) ? ' lc-light' : ''}" style="--c:${esc(D.color)};min-height:0;padding:0;box-shadow:none;border-radius:9px;max-width:none"><span class="stripe"></span></span>${esc(name)}<br><span class="small muted" style="font-weight:400">${esc(sub)}</span></label>`).join('');
  const custom = !SWATCHES.includes(D.color.toLowerCase());
  $('swatches').innerHTML = SWATCHES.map(c => `<button type="button" data-c="${c}" style="background:${c}" aria-label="Color ${c}" aria-pressed="${c === D.color.toLowerCase()}"></button>`).join('')
    + `<input type="color" id="colorCustom" value="${esc(D.color)}" aria-label="Pick any color"${custom ? ' style="box-shadow:0 0 0 3px var(--ink)"' : ''}>`;
  $('designPreview').innerHTML = Shop.cardHTML({ shop: S.name, logo, theme: D.theme, color: D.color, name: 'Sample Customer', code: (S.code_prefix || 'BB') + '-12345',
    points: Math.round(S.reward_goal * .64), goal: S.reward_goal, reward: S.reward_text, qr: Shop.qrSvg('PREVIEW') });
  $('designSave').disabled = !designDirty;
}
const lumLight = hex => { const n = parseInt(Shop.okColor(hex).slice(1), 16), f = v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }; return .2126 * f(n >> 16) + .7152 * f(n >> 8 & 255) + .0722 * f(n & 255) > .45; };
function designChange(p) { Object.assign(D, p); designDirty = true; $('designMsg').textContent = 'Not saved yet'; renderDesign(); }
$('themes').addEventListener('change', e => { if (e.target.name === 'cardTheme') designChange({ theme: e.target.value }); });
$('swatches').addEventListener('click', e => { const b = e.target.closest('[data-c]'); if (b) designChange({ color: b.dataset.c }); });
$('swatches').addEventListener('input', e => { if (e.target.id === 'colorCustom') { D.color = e.target.value; designDirty = true; $('designMsg').textContent = 'Not saved yet'; $('designPreview').innerHTML = ''; renderDesign(); } });
$('logoPick').addEventListener('click', () => $('logoFile').click());
$('logoFile').addEventListener('change', async e => {
  const f = e.target.files[0]; e.target.value = ''; if (!f) return;
  try {
    const blob = await Shop.shrinkImage(f);
    if (D.preview) URL.revokeObjectURL(D.preview);
    designChange({ blob, preview: URL.createObjectURL(blob) });
  } catch (err) { toast(err.message); }
});
$('logoRemove').addEventListener('click', () => { if (D.preview) URL.revokeObjectURL(D.preview); designChange({ blob: null, preview: '', logo: '' }); });
$('designSave').addEventListener('click', async () => {
  const btn = $('designSave'); busy(btn, true);
  let logo = D.logo;
  if (D.blob) {
    const path = `${S.id}/logo-${Date.now()}.png`;
    const up = await sb.storage.from('logos').upload(path, D.blob, { contentType: 'image/png', cacheControl: '31536000' });
    if (up.error) { busy(btn, false); return toast('Logo upload failed: ' + friendly(up.error)); }
    logo = sb.storage.from('logos').getPublicUrl(path).data.publicUrl;
  }
  const { data, error } = await sb.from('shops').update({ card_theme: D.theme, card_color: Shop.okColor(D.color), logo_url: logo }).eq('id', shop.id).select().single();
  busy(btn, false);
  if (error) return toast(friendly(error));
  S = data; if (D.preview) URL.revokeObjectURL(D.preview);
  designDirty = false; loadDesign(true); $('designMsg').textContent = 'Saved. Customer cards update right away.'; toast('Card design saved');
});

/* ---------- getting started (owners) ---------- */
function renderGetStarted() {
  const box = $('getStarted');
  if (!S || !isOwner) { box.hidden = true; return; }
  let hide = false, poster = false;
  try { hide = localStorage.getItem('bbGsHide:' + S.id) === '1'; poster = localStorage.getItem('bbPoster:' + S.id) === '1'; } catch (_) {}
  const steps = [
    ['Set your rewards', 'Points per dollar, the reward and the sign-up bonus.', S.reward_text !== '$25 off your next service' || Number(S.points_per_dollar) !== 1 || S.reward_goal !== 500 || !!S.address, '#program', 'Program'],
    ['Add your shop address', 'Shows on cards with a Directions link.', !!S.address, '#program', 'Add'],
    ['Add your Google review link', 'Lets you ask for reviews in one tap.', !!S.review_url, '#program', 'Add'],
    ['Print your counter poster', 'Customers scan it to join.', poster, 'poster.html?s=' + encodeURIComponent(S.slug), 'Print'],
    ['Sign up your first customer', 'Use "Add a new customer" below, or scan the poster yourself.', C.size > 0, '', '']
  ];
  const done = steps.filter(s => s[2]).length;
  if (hide || done === steps.length) { box.hidden = true; return; }
  box.innerHTML = `<div class="row" style="justify-content:space-between;align-items:center"><h3>Get ${esc(S.name)} ready</h3><button type="button" class="alt" id="gsHide" style="min-height:36px;padding:0 12px;font-size:14px">Hide</button></div>
    <p class="muted small">${done} of ${steps.length} done. About 10 minutes in total.</p>
    <div class="bar"><i style="width:${done / steps.length * 100}%"></i></div>
    <ol>${steps.map(([t, d, ok, href, label]) => `<li class="${ok ? 'done' : ''}"><span class="tick">${ok ? '\u2713' : ''}</span><b>${esc(t)}<br><span class="small muted" style="font-weight:400;text-decoration:none">${esc(d)}</span></b>${!ok && href ? `<a class="btn alt" href="${esc(href)}"${href.startsWith('poster') ? ' target="_blank" rel="noopener" data-poster' : ''}>${esc(label)}</a>` : ''}</li>`).join('')}</ol>`;
  box.hidden = false;
  $('gsHide').onclick = () => { try { localStorage.setItem('bbGsHide:' + S.id, '1'); } catch (_) {} box.hidden = true; };
  const pl = box.querySelector('[data-poster]');
  if (pl) pl.addEventListener('click', () => { try { localStorage.setItem('bbPoster:' + S.id, '1'); } catch (_) {} setTimeout(renderGetStarted, 500); });
}

/* ---------- boot ---------- */
Shop.installBar(document.querySelector('main'), { key: 'app', text: 'Install BayBack on this device so the counter app opens in one tap.' });
if (window.Extras) { Extras.enhanceVehicle($('nCar'), { vin: true }); Extras.enhanceVehicle($('xCar'), { vin: true }); Extras.enhanceAddress($('pAddr')); }
if (!sb) { Shop.setupNotice($('setup')); route(); $('lBtn').disabled = true; }
else {
  let uid;
  sb.auth.onAuthStateChange((ev, session) => {
    const next = session ? session.user.id : null;
    if (next === uid && ev !== 'INITIAL_SESSION') return;   // token refresh etc.
    uid = next;
    setTimeout(() => start(session), 0);                      // don't call Supabase inside the callback
  });
}

/* ---------- coupons at the counter ---------- */
let OFFERS = [];
const expTxt = d => d ? ' · good through ' + fmtD(d) : '';
function drawOffers() {
  $('offBox').hidden = !OFFERS.length;
  $('offBtns').innerHTML = OFFERS.map(o => `<button type="button" class="red" data-offer="${esc(o.id)}"><span>Use coupon: ${esc(o.title)}</span><small>${o.code ? 'Code ' + esc(o.code) : 'Coupon'}${esc(expTxt(o.expires_on))}</small></button>`).join('');
}
async function loadOffers(c) {
  OFFERS = []; drawOffers();
  const { data } = await sb.rpc('customer_offers_list', { p_customer: c.id });
  if (sel === c.id) { OFFERS = data || []; drawOffers(); }
}
$('offBtns').addEventListener('click', async e => {
  const b = e.target.closest('button[data-offer]'); const c = C.get(sel); if (!b || !c) return;
  const o = OFFERS.find(x => String(x.id) === b.dataset.offer); if (!o) return;
  if (b.dataset.armed !== '1') { b.dataset.armed = '1'; b.querySelector('span').textContent = 'Tap again to use ' + o.title; setTimeout(() => { if (b.isConnected) { b.dataset.armed = ''; b.querySelector('span').textContent = 'Use coupon: ' + o.title; } }, 4000); return; }
  const left = await rpc('use_offer', { p_offer: o.id }, b);
  if (left) { OFFERS = left; drawOffers(); toast('Coupon used: ' + o.title); }
});

/* ---------- campaigns ---------- */
const AUD = { all: 'Everyone', away: 'Not seen in', due: 'Service due soon', birthday: 'Birthdays this month', new: 'New members' };
const IDEAS = {
  oil: ['$15 off any oil change', 'Good for the next two weeks. Just show this at the counter.', 'OIL15', 14],
  back: ["We miss you! 10% off your next visit", "It's been a while. Come back and we'll take 10% off any service.", 'MISSYOU', 30],
  bday: ['Happy birthday! $20 off any service', 'Our gift to you this month.', 'BDAY20', 31],
  season: ['Free winter check with any service', 'Battery, tires, wipers and fluids checked free.', 'WINTER', 30]
};
let campTimer = 0;
function campAud() { return $('cAud').value; }
async function countCamp() {
  $('cDaysL').hidden = campAud() !== 'away';
  if (!shop || !isOwner) return;
  $('cCount').textContent = 'Counting…';
  const { data, error } = await sb.rpc('campaign_preview', { p_shop: shop.id, p_audience: campAud(), p_days: +$('cDays').value });
  if (error) { $('cCount').textContent = friendly(error); return; }
  $('cCount').innerHTML = `<b>${data.total} customer${data.total == 1 ? '' : 's'}</b> in this group: ${data.email} by email, ${data.push} by phone notification${data.text_only ? `, ${data.text_only} you can text yourself` : ''}. Everyone gets it on their card.`;
}
['cAud', 'cDays'].forEach(id => $(id).addEventListener('change', countCamp));
$('cIdeas').addEventListener('click', e => {
  const b = e.target.closest('[data-idea]'); if (!b) return; const [t, d, code, days] = IDEAS[b.dataset.idea];
  $('cTitle').value = t; $('cBody').value = d; $('cCode').value = code; $('cExp').value = localDate(new Date(Date.now() + days * 864e5));
  if (b.dataset.idea === 'back') $('cAud').value = 'away'; if (b.dataset.idea === 'bday') $('cAud').value = 'birthday'; countCamp();
});
async function renderCamp() {
  if (!shop) return;
  renderAuto();
  if (!isOwner) { $('campList').innerHTML = '<li class="muted">Only the shop owner can send campaigns.</li>'; return; }
  countCamp();
  const { data } = await sb.rpc('campaign_stats', { p_shop: shop.id });
  const list = data || [];
  $('campList').innerHTML = list.length ? list.map(k => `<li><span><b>${esc(k.title)}</b>${k.code ? ' · ' + esc(k.code) : ''}<br><span class="muted small">${fmtD(k.created_at)} · ${esc(AUD[k.audience] || k.audience)}${k.audience === 'away' ? ' ' + k.away_days + ' days' : ''}${esc(expTxt(k.expires_on))}</span><br>
    <span class="small">${k.recipients} customers · ${k.emailed} emailed · ${k.pushed} notified · <b>${k.used} used</b></span></span>
    <button type="button" class="alt" style="min-height:38px" data-texts="${esc(k.id)}">Texts</button></li>`).join('') : '<li class="muted">Nothing sent yet.</li>';
}
$('campList').addEventListener('click', async e => {
  const b = e.target.closest('[data-texts]'); if (!b) return;
  const { data: k } = await sb.from('campaigns').select('*').eq('id', b.dataset.texts).single();
  const { data, error } = await sb.rpc('campaign_text_list', { p_campaign: +b.dataset.texts });
  if (error) return toast(friendly(error));
  $('campTexts').hidden = false;
  $('campTextList').innerHTML = (data || []).length ? data.map(c => `<li><span>${esc(c.name)}<br><span class="muted small">${esc(c.phone)}</span></span>${smsBtn({ ...c, texts_ok: true }, campText(c, k))}</li>`).join('') : '<li class="muted">No one to text. Everyone in this campaign got an email or notification.</li>';
  $('campTexts').scrollIntoView({ behavior: 'smooth', block: 'nearest' });
});
const campText = (c, k) => `Hi ${first(c)}, a special from ${S.name}: ${k.title}${k.code ? ' (code ' + k.code + ')' : ''}${k.expires_on ? ', good through ' + fmtD(k.expires_on) : ''}. It's on your card: ${cardUrl(c)}`;
$('campForm').addEventListener('submit', async e => {
  e.preventDefault();
  if (!$('cEmail').checked && !$('cPush').checked && !confirm('No email or notification is picked. Save it only on cards?')) return;
  const n = await rpc('create_campaign', { p_shop: shop.id, p_title: $('cTitle').value.trim(), p_body: $('cBody').value.trim(), p_code: $('cCode').value.trim(),
    p_expires: $('cExp').value || null, p_audience: campAud(), p_days: +$('cDays').value, p_email: $('cEmail').checked, p_push: $('cPush').checked }, $('cSend'));
  if (!n) return;
  toast(`Sent to ${n.recipients} customers` + (n.recipients ? ` (${n.emailed_now} emails now, ${n.pushed} notifications)` : ''));
  ['cTitle', 'cBody', 'cCode', 'cExp'].forEach(id => $(id).value = '');
  renderCamp();
});

/* ---------- automatic offers ---------- */
const AUTO_NAME = { away100: 'Not seen in 100 days', away180: 'Not seen in 180 days', away365: 'Not seen in a year', birthday: 'Birthday' };
async function renderAuto() {
  if (!shop || !isOwner) { $('autoForm').hidden = true; return; }
  $('autoForm').hidden = false;
  const { data, error } = await sb.rpc('auto_offers', { p_shop: shop.id });
  if (error) { $('autoRows').innerHTML = `<p class="muted">${esc(friendly(error))}</p>`; return; }
  $('autoRows').innerHTML = (data || []).map(a => `<div class="auto${a.on ? '' : ' off'}" data-kind="${esc(a.kind)}">
    <label class="check"><input type="checkbox" class="aOn" ${a.on ? 'checked' : ''}> <b>${AUTO_NAME[a.kind] || esc(a.kind)}</b>${a.sent ? `<span class="muted small" style="margin-left:auto">${a.sent} sent · ${a.used} used</span>` : ''}</label>
    <div class="form abody">
      <label class="full">Headline<input class="aTitle" maxlength="80" required value="${esc(a.title)}"></label>
      <label class="full">Details<textarea class="aBody" maxlength="400" rows="2">${esc(a.body)}</textarea></label>
      <label>Coupon code<input class="aCode" maxlength="30" value="${esc(a.code)}" style="text-transform:uppercase"></label>
      <label>Good for (days)<input class="aDays" type="number" min="1" max="365" required value="${esc(a.valid_days)}"></label>
      <label class="check"><input type="checkbox" class="aEmail" ${a.by_email ? 'checked' : ''}> Email</label>
      <label class="check"><input type="checkbox" class="aPush" ${a.by_push ? 'checked' : ''}> Phone notification</label>
    </div></div>`).join('');
}
$('autoRows').addEventListener('change', e => { if (e.target.classList.contains('aOn')) e.target.closest('.auto').classList.toggle('off', !e.target.checked); });
$('autoForm').addEventListener('submit', async e => {
  e.preventDefault(); busy($('autoSave'), true);
  let err = null;
  for (const r of document.querySelectorAll('#autoRows .auto')) {
    const v = cls => r.querySelector(cls);
    const { error } = await sb.rpc('save_auto_offer', { p_shop: shop.id, p_kind: r.dataset.kind, p_on: v('.aOn').checked, p_title: v('.aTitle').value.trim(),
      p_body: v('.aBody').value.trim(), p_code: v('.aCode').value.trim(), p_valid_days: +v('.aDays').value, p_email: v('.aEmail').checked, p_push: v('.aPush').checked });
    if (error) { err = error; break; }
  }
  busy($('autoSave'), false);
  if (err) return toast(friendly(err));
  const on = [...document.querySelectorAll('#autoRows .aOn:checked')].length;
  toast(on ? `Saved. ${on} automatic offer${on > 1 ? 's' : ''} on. They go out each morning.` : 'Saved. Automatic offers are off.');
  renderAuto();
});
}
