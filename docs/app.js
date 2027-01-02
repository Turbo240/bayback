// BayBack app: sign in, create a shop, front desk, dashboard, program settings.
{
const $ = id => document.getElementById(id);
const { sb, esc, money, fmtD, parseD, localDate, digits, toast, friendly, tr, svcName } = Shop;
// Messages to a customer go out in the customer's language; L for our words, P for the shop's own texts.
const L = (c, en, es) => c && c.lang === 'es' ? es : en;
const P = (c, en, es) => c && c.lang === 'es' && es && String(es).trim() ? es : en;
const fmtFor = (c, v) => { if (!v) return ''; const d = typeof v === 'string' && v.length === 10 ? parseD(v) : new Date(v); return d.toLocaleDateString(L(c, 'en-US', 'es-US'), { month: 'short', day: 'numeric', year: 'numeric' }); };
const SEG_ES = ['Activo', 'Enfriándose', 'En riesgo', 'Perdido'];
const segName = i => tr(SEGS[i][0], SEG_ES[i]);
const noteTr = n => !n || Shop.lang !== 'es' ? n : n === 'Welcome bonus' ? 'Bono de bienvenida' : Shop.SVC_ES[n] || n.replace(/^Redeemed: /, 'Canjeado: ').replace(/^Used coupon: /, 'Cupón usado: ').replace(/^Redeemed /, 'Canjeado ').replace(/^Adjustment/, 'Ajuste');
const DAY = 86400000;
const SEGS = [['Active', '#1c9c4a'], ['Cooling', '#e0a100'], ['At risk', '#e0661b'], ['Lost', '#8a93a2']];

let isAdmin = null;
let me = null, isOwner = false, S = null, sel = null, shops = [], shop = null;
const C = new Map();
let recent = [];            // activity from the last 30 days, for the dashboard
const histCache = new Map();

/* ---------- helpers ---------- */
const daysSince = c => Math.floor((Date.now() - new Date(c.last_visit_at || c.joined_at).getTime()) / DAY);
const segOf = c => { const d = daysSince(c); return d <= 60 ? 0 : d <= 120 ? 1 : d <= 240 ? 2 : 3; };
const first = c => (c.name || '').trim().split(/\s+/)[0];
const cardUrl = c => new URL('card.html?t=' + c.card_token + (c.lang === 'es' ? '&lang=es' : ''), location.href).href;
const shopPhone = c => (S && S.booking_url ? L(c, ', book online at ', ', reserve en línea en ') + S.booking_url : '') + (S && S.phone ? L(c, ' or call ', ' o llame al ') + S.phone : '');
const textDue = c => L(c, `Hi ${first(c)}, it's ${S.name}. Your ${c.vehicle || 'vehicle'} is due${c.next_service_note ? ' for ' + c.next_service_note.replace(/^./, m => m.toLowerCase()) : ' for service'}${c.next_service_date ? ' on ' + fmtFor(c, c.next_service_date) : ''}. You have ${c.points} reward points. Reply to book${shopPhone(c)}.`,
  `Hola ${first(c)}, le saluda ${S.name}. A su ${c.vehicle || 'vehículo'} le toca${c.next_service_note ? ' ' + c.next_service_note.replace(/^./, m => m.toLowerCase()) : ' servicio'}${c.next_service_date ? ' el ' + fmtFor(c, c.next_service_date) : ''}. Tiene ${c.points} puntos de recompensa. Responda para reservar${shopPhone(c)}.`);
const textBack = c => L(c, `Hi ${first(c)}, it's ${S.name}. We haven't seen your ${c.vehicle || 'car'} in a while. You have ${c.points} reward points waiting. Reply to book${shopPhone(c)}.`,
  `Hola ${first(c)}, le saluda ${S.name}. Hace tiempo que no vemos su ${c.vehicle || 'carro'}. Tiene ${c.points} puntos de recompensa esperándolo. Responda para reservar${shopPhone(c)}.`);
const SERVICES = ['Oil change','Brakes','Tires','Inspection','Alignment','Battery','Diagnostics','A/C','Engine','Transmission','Other'];
const stampOn = () => !!(S && S.stamp_on);
const isOilStamp = () => stampOn() && svcPicked() === 'Oil change';
const svcPicked = () => (document.querySelector('#svcChips input:checked') || {}).value || '';
let RULES = [], TIERS = [], DUE = new Map();   // DUE: customer id -> soonest due row (what was sent and when)
const tiersList = () => (TIERS.length ? TIERS : (S ? [{ id: 0, points: S.reward_goal, title: S.reward_text }] : [])).slice().sort((a, b) => a.points - b.points);
const ruleFor = svc => RULES.find(r => r.service === svc);
const addMonths = (n) => { const d = new Date(); d.setMonth(d.getMonth() + Number(n || 3)); return d; };
function renderChips() {
  $('svcChips').innerHTML = SERVICES.map(s => `<label class="${s === 'Oil change' ? 'oil' : ''}"><input type="radio" name="svc" value="${esc(s)}"><span>${esc(svcName(s))}</span></label>`).join('');
}
function updateEarnForm() {
  if (!$('svcChips').children.length) renderChips();
  const svc = svcPicked(), oil = isOilStamp();
  $('eAmtLbl').textContent = oil ? tr('Invoice total ($, optional)', 'Total de factura ($, opcional)') : tr('Invoice total ($)', 'Total de factura ($)');
  $('eAmt').required = !oil && !!svc;
  $('eBtn').textContent = !svc ? tr('Pick a service', 'Elija un servicio') : oil ? tr('Add oil change stamp', 'Agregar sello de cambio de aceite') : tr('Add points', 'Agregar puntos');
  $('eBtn').disabled = !svc;
  const rr = ruleFor(svc);
  $('eHint').textContent = rr && rr.remind && S ? tr('Next ' + svc.toLowerCase().replace('tires', 'tire rotation') + ' reminder will be set for ' + fmtD(localDate(addMonths(rr.months))) + '.',
    'El próximo recordatorio de ' + ruleName(svc).toLowerCase() + ' será el ' + fmtD(localDate(addMonths(rr.months))) + '.') : '';
}
$('svcChips').addEventListener('change', updateEarnForm);
const textReward = c => L(c, `Hi ${first(c)}, good news from ${S.name}: you've earned ${S.reward_text}! Mention it on your next visit. Your card: ${cardUrl(c)}`,
  `Hola ${first(c)}, buenas noticias de ${S.name}: ¡ganó ${P(c, S.reward_text, S.reward_text_es)}! Menciónelo en su próxima visita. Su tarjeta: ${cardUrl(c)}`);
const textLink = c => L(c, `Hi ${first(c)}, here's your ${S.name} rewards card. Save it to your home screen: ${cardUrl(c)}`,
  `Hola ${first(c)}, aquí está su tarjeta de recompensas de ${S.name}. Guárdela en su pantalla de inicio: ${cardUrl(c)}`);
const textReview = c => L(c, `Hi ${first(c)}, thanks for choosing ${S.name}! If we took good care of your ${c.vehicle || 'car'}, would you leave us a quick Google review? It really helps a small shop: ${S.review_url}`,
  `Hola ${first(c)}, ¡gracias por elegir ${S.name}! Si cuidamos bien de su ${c.vehicle || 'carro'}, ¿nos dejaría una reseña rápida en Google? Ayuda mucho a un taller pequeño: ${S.review_url}`);
const textBday = c => L(c, `Happy birthday ${first(c)}! From all of us at ${S.name}. Stop by this month and we'll take care of you.`,
  `¡Feliz cumpleaños, ${first(c)}! De parte de todos en ${S.name}. Pase este mes y lo atendemos con gusto.`);
const smsBtn = (c, body, label = tr('Text', 'Texto')) => c.phone && c.texts_ok !== false ? `<a class="btn alt" href="${esc(Shop.smsLink(c.phone, body))}">${label}</a>` : '';
function busy(btn, on, text) { if (!btn) return; if (on) { btn.dataset.t = btn.textContent; btn.textContent = text || tr('Saving…', 'Guardando…'); btn.disabled = true; } else { btn.textContent = btn.dataset.t || btn.textContent; btn.disabled = false; } }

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
  $('authTitle').textContent = signup ? tr('Start your free trial', 'Empiece su prueba gratis') : tr('Sign in', 'Iniciar sesión');
  $('authSub').textContent = signup ? tr('14 days free. No card needed. Set up takes about 5 minutes.', '14 días gratis. No se necesita tarjeta. Configurarlo toma unos 5 minutos.') : tr('For shop owners and staff.', 'Para dueños y personal de talleres.');
  $('lBtn').textContent = signup ? tr('Create account', 'Crear cuenta') : tr('Sign in', 'Iniciar sesión');
  $('lPass').autocomplete = signup ? 'new-password' : 'current-password';
  $('authSwap').innerHTML = signup ? tr('Already have an account? <a href="#signin">Sign in</a>', '¿Ya tiene cuenta? <a href="#signin">Iniciar sesión</a>')
    : tr('New to BayBack? <a href="#signup">Start your free 14-day trial</a>', '¿Nuevo en BayBack? <a href="#signup">Empiece su prueba gratis de 14 días</a>');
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
  if (isAdmin === null) { const r = await sb.rpc('is_platform_admin'); isAdmin = !r.error && r.data === true; $('adminLink').hidden = !isAdmin; }
  // The BayBack admin login has no shop of its own: send it straight to the admin page.
  if (!shop && isAdmin) { location.href = 'admin.html'; return; }
  if (!shop) { $('trial').hidden = true; route(); return; }
  try { localStorage.setItem('bbShop', shop.id); } catch (_) {}
  isOwner = shop.role === 'owner';
  $('whoName').textContent = me.email + (isOwner ? tr(' · owner', ' · dueño') : '');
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
  const btns = isOwner && pay.length ? pay.map(([n, u]) => `<a class="btn red" style="min-height:40px" target="_blank" rel="noopener" href="${esc(u + (u.includes('?') ? '&' : '?') + q)}">${tr('Subscribe', 'Suscribirse')}: ${n}</a>`).join(' ')
    : isOwner ? tr(`<span>Email <b>${esc(Shop.cfgGet('SUPPORT_EMAIL'))}</b> to subscribe.</span>`, `<span>Escriba a <b>${esc(Shop.cfgGet('SUPPORT_EMAIL'))}</b> para suscribirse.</span>`) : tr('<span>Ask the shop owner to subscribe.</span>', '<span>Pídale al dueño del taller que se suscriba.</span>');
  t.innerHTML = `<div class="row" style="align-items:center;justify-content:space-between"><span><b>${shop.active ? tr(`Free trial: ${left} day${left === 1 ? '' : 's'} left.`, `Prueba gratis: ${left === 1 ? 'queda 1 día' : 'quedan ' + left + ' días'}.`) : shop.status === 'past_due' ? tr('Payment problem.', 'Problema con el pago.') : tr('Your trial has ended.', 'Su prueba terminó.')}</b>
    ${shop.active ? tr('Everything works during the trial.', 'Todo funciona durante la prueba.') : tr('Customers can still see their cards, but you can\u2019t log points until you subscribe.', 'Los clientes aún ven sus tarjetas, pero no puede registrar puntos hasta que se suscriba.')}</span>
    <span class="row">${btns}</span></div>`;
  t.hidden = false;
}
$('loginForm').addEventListener('submit', async e => {
  e.preventDefault(); $('lErr').textContent = '';
  const email = $('lEmail').value.trim(), password = $('lPass').value;
  if (signupMode) {
    if (password.length < 8) return $('lErr').textContent = tr('Use a password of at least 8 characters.', 'Use una contraseña de al menos 8 caracteres.');
    busy($('lBtn'), true, tr('Creating account…', 'Creando cuenta…'));
    const { data, error } = await sb.auth.signUp({ email, password, options: { emailRedirectTo: new URL('app.html', location.href).href } });
    busy($('lBtn'), false);
    if (error) return $('lErr').textContent = friendly(error);
    $('lPass').value = '';
    if (!data.session) { location.hash = 'signin'; $('lErr').textContent = ''; toast(tr('Check your email (and your spam folder) and tap the link to confirm.', 'Revise su correo (y la carpeta de spam) y toque el enlace para confirmar.')); $('authSub').textContent = tr('We sent a confirmation link to ' + email + '. Tap it, then sign in. Don\'t see it? Check your spam or junk folder and mark it "Not spam".', 'Enviamos un enlace de confirmación a ' + email + '. Tóquelo y luego inicie sesión. ¿No lo ve? Revise la carpeta de spam o correo no deseado y márquelo como «No es spam».'); }
    return;
  }
  busy($('lBtn'), true, tr('Signing in…', 'Entrando…'));
  const { error } = await sb.auth.signInWithPassword({ email, password });
  busy($('lBtn'), false);
  if (error) $('lErr').textContent = friendly(error);
  else $('lPass').value = '';
});
// Create a shop
let slugTouched = false;
const joinUrl = slug => new URL('join.html?s=' + encodeURIComponent(slug), location.href).href;
function slugPrev() { $('cSlugPrev').textContent = $('cSlug').value ? tr('Customers will join at ', 'Los clientes se unirán en ') + joinUrl($('cSlug').value) : ''; }
$('cName').addEventListener('input', () => { if (!slugTouched) { $('cSlug').value = Shop.slugify($('cName').value); slugPrev(); } });
$('cSlug').addEventListener('input', () => { slugTouched = true; const v = Shop.slugify($('cSlug').value); if (v !== $('cSlug').value.replace(/-$/, '')) $('cSlug').value = v; slugPrev(); });
$('shopForm').addEventListener('submit', async e => {
  e.preventDefault(); $('cErr').textContent = '';
  const slug = Shop.slugify($('cSlug').value);
  if (slug.length < 3) return $('cErr').textContent = tr('Pick a link name of at least 3 letters or numbers.', 'Elija un nombre de enlace de al menos 3 letras o números.');
  busy($('cBtn'), true, tr('Creating…', 'Creando…'));
  const { data, error } = await sb.rpc('create_shop', { p_name: $('cName').value.trim(), p_slug: slug, p_phone: $('cPhone').value.trim() });
  busy($('cBtn'), false);
  if (error) return $('cErr').textContent = friendly(error);
  location.hash = 'program';
  await loadShops(data.id);
  toast(tr('Your shop is ready. Set your rewards, then print your poster.', 'Su taller está listo. Fije sus recompensas y luego imprima su cartel.'));
});
$('shopForm').addEventListener('click', e => { if (e.target.id === 'recheck') { e.preventDefault(); loadShops(); } });
$('signOut').addEventListener('click', async () => { C.clear(); sel = null; isAdmin = null; $('adminLink').hidden = true; location.hash = ''; await sb.auth.signOut(); });

/* ---------- data ---------- */
async function loadAll() {
  const since = new Date(Date.now() - 30 * DAY).toISOString();
  const [cs, st, ac, rl, tt, du] = await Promise.all([
    sb.from('customers').select('*').eq('shop_id', shop.id).order('last_visit_at', { ascending: false }).limit(5000),
    sb.from('shops').select('*').eq('id', shop.id).single(),
    sb.from('activity').select('customer_id,kind,points,amount,created_at').eq('shop_id', shop.id).gte('created_at', since).limit(5000),
    sb.from('service_rules').select('*').eq('shop_id', shop.id),
    sb.from('reward_tiers').select('*').eq('shop_id', shop.id).order('points', { ascending: true }),
    sb.from('customer_due').select('*').eq('shop_id', shop.id).order('due_date', { ascending: true }).limit(5000)
  ]);
  if (cs.error) toast(friendly(cs.error));
  C.clear(); (cs.data || []).forEach(c => C.set(c.id, c));
  S = st.data || S; recent = ac.data || []; RULES = (rl && rl.data) || []; TIERS = (tt && tt.data) || [];
  DUE.clear(); ((du && du.data) || []).forEach(d => { if (!DUE.has(d.customer_id)) DUE.set(d.customer_id, d); });
  histCache.clear();
  applySettings(); loadDesign(); renderList(); renderDetail(); renderGetStarted(); if (location.hash === '#dashboard') renderDash();
  if (isOwner) loadTeam();
}
async function refreshDue() {
  const { data } = await sb.from('customer_due').select('*').eq('shop_id', shop.id).order('due_date', { ascending: true }).limit(5000);
  DUE.clear(); (data || []).forEach(d => { if (!DUE.has(d.customer_id)) DUE.set(d.customer_id, d); });
  if (location.hash === '#dashboard') renderDash();
}
// What has gone out for this due date, in words.
function dueStatus(c, d) {
  const r = DUE.get(c.id); if (!r) return '';
  const bits = [];
  if (r.emailed_at) bits.push(tr('emailed ', 'correo ') + fmtD(r.emailed_at));
  if (r.pushed_at) bits.push(tr('notified ', 'notificación ') + fmtD(r.pushed_at));
  if (r.nudged_at && r.nudged_at !== r.emailed_at) bits.push(tr('reminded again ', 'recordado otra vez ') + fmtD(r.nudged_at));
  if (!bits.length) {
    if (!S.reminders_on) return tr('Automatic reminders are off', 'Recordatorios automáticos desactivados');
    return d <= 7 ? tr('Reminder goes out tomorrow morning', 'El recordatorio sale mañana temprano') : tr('Reminder goes out a week before', 'El recordatorio sale una semana antes');
  }
  return bits.join(' · ');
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
      <span class="muted small">${esc(c.vehicle || tr('No vehicle', 'Sin vehículo'))} · ${esc(c.code)}${c.lang === 'es' ? ' · ES' : ''}</span></button></li>`).join('')
    : `<li class="empty">${C.size ? tr('No match. Add them as a new customer below.', 'Sin resultados. Agréguelo como cliente nuevo abajo.') : tr('No customers yet. Add the first one below, or have customers scan your counter poster.', 'Aún no hay clientes. Agregue el primero abajo o pida a los clientes que escaneen su cartel.')}</li>`;
}
async function renderDetail() {
  const c = C.get(sel);
  $('dEmpty').hidden = !!c; $('dBody').hidden = !c;
  if (!c || !S) return;
  const tl0 = tiersList(), tgt = (tl0.find(t => t.points > c.points) || tl0[tl0.length - 1] || { points: S.reward_goal }).points;
  const pct = Math.min(100, c.points / tgt * 100), seg = SEGS[segOf(c)];
  $('dInfo').innerHTML = `<div class="row" style="justify-content:space-between;align-items:start">
      <div><h2>${esc(c.name)}</h2><div class="muted">${esc(c.vehicle || tr('No vehicle', 'Sin vehículo'))}${c.mileage ? ' · ' + Number(c.mileage).toLocaleString() + tr(' mi', ' millas') : ''}</div>
      <div class="muted small">${esc(c.phone || tr('No phone', 'Sin teléfono'))}${c.email ? ' · ' + esc(c.email) : ''} · ${tr('Card', 'Tarjeta')} ${esc(c.code)} · ${c.lang === 'es' ? tr('Speaks Spanish', 'Habla español') : tr('English', 'Inglés')}</div></div>
      <span class="chip" style="background:${seg[1]};color:#fff">${segName(segOf(c))}</span></div>
    <div style="margin-top:14px" class="big">${c.points}<span style="font-size:22px;color:var(--soft)"> pts</span></div>
    <div class="meter"><i style="width:${pct}%"></i></div>
    <div class="muted small">${tr(`${c.visits} visits · ${money(c.spent)} spent · last visit ${fmtD(c.last_visit_at)}${c.next_service_date ? ' · next service ' + esc(fmtD(c.next_service_date)) : ''}`,
      `${c.visits} visitas · ${money(c.spent)} gastado · última visita ${fmtD(c.last_visit_at)}${c.next_service_date ? ' · próximo servicio ' + esc(fmtD(c.next_service_date)) : ''}`)}</div>`;
  const tl = tiersList(), next = tl.find(t => t.points > c.points), canUse = tl.filter(t => t.points <= c.points);
  $('rInfo').textContent = (canUse.length ? tr('Can use now: ', 'Puede usar ya: ') + canUse.map(t => t.title).join(', ') + '. ' : '') + (next ? tr(`${(next.points - c.points).toLocaleString()} more points to ${next.title}.`, `Faltan ${(next.points - c.points).toLocaleString()} puntos para ${next.title}.`) : '');
  $('tierBtns').innerHTML = tl.map(t => `<button type="button" class="${t.points <= c.points ? 'red' : 'alt'}" data-tier="${esc(t.id)}" ${t.points <= c.points ? '' : 'disabled'}>
      <span>${tr('Redeem: ', 'Canjear: ')}${esc(t.title)}</span><small>${Number(t.points).toLocaleString()} ${tr('points', 'puntos')}</small></button>`).join('');
  loadOffers(c);
  $('stBox').hidden = !stampOn();
  if (stampOn()) {
    const st = c.stamps || 0, full = st >= S.stamp_goal;
    $('stRow').innerHTML = Shop.stampsHTML(st, S.stamp_goal, 'big');
    $('stInfo').textContent = full ? tr(`${S.stamp_reward} ready (${st} stamps).`, `${S.stamp_reward}: lista (${st} sellos).`) : tr(`${st} of ${S.stamp_goal} oil changes · ${S.stamp_goal - st} more to ${S.stamp_reward.replace(/^./, m => m.toLowerCase())}.`, `${st} de ${S.stamp_goal} cambios de aceite · faltan ${S.stamp_goal - st} para ${S.stamp_reward.replace(/^./, m => m.toLowerCase())}.`);
    $('stampBtn').hidden = !full; $('stampBtn').textContent = tr('Use: ', 'Usar: ') + S.stamp_reward;
  }
  const sl = $('sendLink');
  if (c.phone) { sl.href = Shop.smsLink(c.phone, textLink(c)); sl.hidden = false; } else sl.hidden = true;
  const ar = $('askReview');
  if (c.phone && S.review_url && c.texts_ok !== false) { ar.href = Shop.smsLink(c.phone, textReview(c)); ar.hidden = false; } else ar.hidden = true;
  let h = histCache.get(c.id);
  if (!h) {
    $('dHist').innerHTML = `<li class="muted">${tr('Loading…', 'Cargando…')}</li>`;
    const r = await sb.from('activity').select('*').eq('customer_id', c.id).order('created_at', { ascending: false }).limit(30);
    h = r.data || []; histCache.set(c.id, h);
    if (sel !== c.id) return;
  }
  $('dHist').innerHTML = h.map(x => `<li><span>${esc(x.service && x.kind !== 'redeem' && x.note !== x.service ? svcName(x.service) + ': ' + noteTr(x.note) : (noteTr(x.note) || x.kind))}<br><span class="muted small">${fmtD(x.created_at)}${x.amount ? ' · ' + money(x.amount) : ''}</span></span>
      ${x.stamps ? `<span class="${x.stamps > 0 ? 'plus' : 'minus'}">${x.stamps > 0 ? tr('+1 stamp', '+1 sello') : x.stamps + tr(' stamps', ' sellos')}</span>` : `<span class="${x.points >= 0 ? 'plus' : 'minus'}">${x.points > 0 ? '+' : ''}${x.points}</span>`}</li>`).join('') || `<li class="muted">${tr('Nothing yet.', 'Nada todavía.')}</li>`;
}
function select(id) {
  sel = id; const c = C.get(id);
  if (c) {
    $('sDate').value = c.next_service_date || ''; $('sNote').value = c.next_service_note || '';
    $('eAmt').value = ''; $('eNote').value = ''; $('eMiles').value = ''; renderChips(); updateEarnForm();
    $('xEmails').checked = c.emails_ok !== false;
    $('xName').value = c.name; $('xPhone').value = c.phone; $('xEmail').value = c.email; $('xCar')._setVehicle ? $('xCar')._setVehicle(c.vehicle) : ($('xCar').value = c.vehicle);
    $('xMiles').value = c.mileage ?? ''; $('xTexts').checked = c.texts_ok !== false; $('xLang').value = c.lang === 'es' ? 'es' : 'en';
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
  let made = data;
  if ($('nLang').value === 'es') { const r = await sb.from('customers').update({ lang: 'es' }).eq('id', data.id).select().single(); if (r.data) made = { ...data, ...r.data }; }
  recent.push({ customer_id: data.id, kind: 'join', points: data.points, created_at: new Date().toISOString() });
  e.target.reset(); $('newBox').open = false; upsert(made); select(made.id);
  toast(tr(`Card ${data.code} created. Tap "Text card link" to send it.`, `Tarjeta ${data.code} creada. Toque «Enviar enlace por texto» para mandarla.`));
});
$('earnForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const svc = svcPicked(); if (!svc) return toast(tr('Pick the service that was done', 'Elija el servicio que se hizo'));
  const amt = $('eAmt').value ? Number($('eAmt').value) : null;
  if (!isOilStamp() && !(amt > 0)) { $('eAmt').focus(); return toast(tr('Enter the invoice total to add points', 'Escriba el total de la factura para agregar puntos')); }
  const before = c.points, beforeSt = c.stamps || 0;
  const n = await rpc('add_service', { p_customer: c.id, p_service: svc, p_amount: amt, p_note: $('eNote').value, p_mileage: $('eMiles').value ? Number($('eMiles').value) : null }, $('eBtn'));
  if (!n) return;
  recent.push({ customer_id: c.id, kind: 'earn', points: n.points - before, amount: amt, created_at: new Date().toISOString() });
  upsert(n); $('eAmt').value = ''; $('eNote').value = ''; $('eMiles').value = ''; renderChips(); updateEarnForm();
  if ((n.stamps || 0) > beforeSt) toast(tr(`Oil change stamp ${Math.min(n.stamps, S.stamp_goal)} of ${S.stamp_goal} for ${first(n)}`, `Sello de cambio de aceite ${Math.min(n.stamps, S.stamp_goal)} de ${S.stamp_goal} para ${first(n)}`) + (n.stamps >= S.stamp_goal && beforeSt < S.stamp_goal ? tr(' · free oil change unlocked!', ' · ¡cambio de aceite gratis desbloqueado!') : ''));
  else toast(tr(`+${n.points - before} points for ${first(n)}`, `+${n.points - before} puntos para ${first(n)}`) + (n.points >= S.reward_goal && before < S.reward_goal ? tr(' · reward unlocked!', ' · ¡recompensa desbloqueada!') : ''));
});
$('svcForm').addEventListener('click', e => {
  const p = e.target.dataset.plus; if (!p) return;
  const d = new Date(); d.setDate(d.getDate() + Number(p)); $('sDate').value = localDate(d);
});
$('svcForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const btn = e.submitter; busy(btn, true);
  const { data, error } = await sb.rpc('set_next_service', { p_customer: c.id, p_date: $('sDate').value || null, p_note: $('sNote').value.trim() });
  busy(btn, false);
  if (error) return toast(friendly(error));
  upsert(data); refreshDue(); toast(S.reminders_on ? tr('Next service saved. We’ll send the reminder automatically.', 'Próximo servicio guardado. Enviaremos el recordatorio automáticamente.') : tr('Next service saved', 'Próximo servicio guardado'));
});
$('tierBtns').addEventListener('click', async e => {
  const b = e.target.closest('button[data-tier]'); const c = C.get(sel); if (!b || !c) return;
  const t = tiersList().find(x => String(x.id) === b.dataset.tier); if (!t) return;
  if (b.dataset.armed !== '1') { b.dataset.armed = '1'; b.querySelector('span').textContent = tr('Tap again to use ', 'Toque otra vez para usar ') + t.title; setTimeout(() => { if (b.isConnected) { b.dataset.armed = ''; b.querySelector('span').textContent = tr('Redeem: ', 'Canjear: ') + t.title; } }, 4000); return; }
  const n = await rpc('redeem_tier', { p_customer: c.id, p_tier: t.id }, b);
  if (n) { upsert(n); toast(tr('Redeemed: ', 'Canjeado: ') + t.title); }
});
$('stampBtn').addEventListener('click', async () => {
  const c = C.get(sel); if (!c) return;
  const n = await rpc('redeem_stamps', { p_customer: c.id }, $('stampBtn'));
  if (n) { upsert(n); toast(tr('Redeemed: ', 'Canjeado: ') + S.stamp_reward); }
});
$('editForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const btn = e.submitter; busy(btn, true);
  const { data, error } = await sb.from('customers').update({ name: $('xName').value.trim(), phone: $('xPhone').value.trim(), email: $('xEmail').value.trim(),
    vehicle: $('xCar').value.trim(), mileage: $('xMiles').value ? Number($('xMiles').value) : null, texts_ok: $('xTexts').checked, emails_ok: $('xEmails').checked, lang: $('xLang').value }).eq('id', c.id).select().single();
  busy(btn, false);
  if (error) return toast(/duplicate|unique/i.test(error.message) ? tr('Another customer already has that phone number.', 'Otro cliente ya tiene ese número de teléfono.') : friendly(error));
  upsert(data); $('editBox').open = false; toast(tr('Saved', 'Guardado'));
});
$('adjForm').addEventListener('submit', async e => {
  e.preventDefault(); const c = C.get(sel); if (!c) return;
  const n = await rpc('adjust_points', { p_customer: c.id, p_points: Math.round(Number($('aPts').value)), p_note: $('aNote').value }, e.submitter);
  if (n) { upsert(n); e.target.reset(); toast(tr('Points corrected', 'Puntos corregidos')); }
});
let delArm = 0;
$('delBtn').addEventListener('click', async () => {
  const c = C.get(sel); if (!c) return;
  if (Date.now() - delArm > 4000) { delArm = Date.now(); $('delBtn').textContent = tr('Tap again to delete ', 'Toque otra vez para eliminar a ') + first(c); setTimeout(() => $('delBtn').textContent = tr('Delete customer', 'Eliminar cliente'), 4000); return; }
  delArm = 0; $('delBtn').textContent = tr('Delete customer', 'Eliminar cliente');
  const { error } = await sb.from('customers').delete().eq('id', c.id);
  if (error) return toast(friendly(error));
  C.delete(c.id); sel = null; renderList(); renderDetail(); toast(tr('Customer deleted', 'Cliente eliminado'));
});

/* ---------- card scanner ---------- */
let stream = null, scanning = false;
const canvas = document.createElement('canvas'), ctx = canvas.getContext('2d', { willReadFrequently: true });
$('scanBtn').addEventListener('click', async () => {
  if (!navigator.mediaDevices?.getUserMedia || typeof jsQR !== 'function') return toast(tr('This browser can\u2019t use the camera. Type the card code instead.', 'Este navegador no puede usar la cámara. Escriba el código de la tarjeta.'));
  try { stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' }, audio: false }); }
  catch (_) { return toast(tr('Camera blocked. Allow camera access for this site, or type the card code.', 'Cámara bloqueada. Permita el acceso a la cámara para este sitio o escriba el código.')); }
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
      if (hit) { stopScan(); location.hash = 'desk'; $('q').value = ''; select(hit.id); toast(tr('Found ', 'Encontrado: ') + hit.name); return; }
      $('scanMsg').textContent = tr('That QR code isn\u2019t one of our cards (', 'Ese código QR no es de nuestras tarjetas (') + r.data.slice(0, 40) + ').';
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
  $('dashHead').textContent = all.length ? tr(`${pctActive}% of your ${all.length} members came in within 60 days`, `El ${pctActive}% de sus ${all.length} miembros vino en los últimos 60 días`) : tr('Dashboard', 'Panel');
  $('stats').innerHTML = [[all.length, tr('members', 'miembros')], [joins, tr('new members, 30 days', 'miembros nuevos, 30 días')], [earn.length, tr('jobs logged, 30 days', 'trabajos registrados, 30 días')], [money(rev).replace(/\.\d\d$/, ''), tr('logged, 30 days', 'registrado, 30 días')], [due.length, tr('services due soon', 'servicios por vencer')]]
    .map(([n, l]) => `<div class="stat"><b>${esc(n)}</b><span class="muted">${l}</span></div>`).join('');
  const max = Math.max(1, ...counts);
  $('segs').innerHTML = SEGS.map(([n, col], i) => `<div class="seg"><span>${segName(i)}</span><span class="bar"><i style="width:${counts[i] / max * 100}%;background:${col}"></i></span><b>${counts[i]}</b></div>`).join('');
  const risk = all.filter(c => segOf(c) >= 2).sort((a, b) => b.spent - a.spent).slice(0, 8);
  const li = (c, sub, btns) => `<li><span><b>${esc(c.name)}</b><br><span class="muted small">${sub}</span></span><span class="btns">${btns}<button class="alt" data-open="${esc(c.id)}">${tr('Open', 'Abrir')}</button></span></li>`;
  $('risk').innerHTML = risk.map(c => li(c, tr(`${daysSince(c)} days away · ${money(c.spent)} lifetime`, `${daysSince(c)} días sin venir · ${money(c.spent)} en total`), smsBtn(c, textBack(c)))).join('') || `<li class="muted">${tr('Nobody at risk right now.', 'Nadie en riesgo por ahora.')}</li>`;
  $('due').innerHTML = due.map(({ c, d }) => li(c, `<span class="chip"${d < 0 ? ' style="background:var(--red);color:#fff"' : ''}>${d < 0 ? tr(-d + ' days overdue', 'vencido hace ' + -d + ' días') : d === 0 ? tr('today', 'hoy') : tr('in ' + d + ' days', 'en ' + d + ' días')}</span> ${esc(c.next_service_note || tr('Service', 'Servicio'))}<br>${esc(dueStatus(c, d))}`,
    (DUE.has(c.id) ? `<button class="alt" data-remind="${esc(c.id)}" title="${tr('Send the reminder again now by email and phone notification', 'Enviar el recordatorio otra vez ahora por correo y notificación')}">${tr('Remind', 'Recordar')}</button>` : '') + smsBtn(c, textDue(c)))).join('') || `<li class="muted">${tr('No services due in the next 30 days.', 'No hay servicios por vencer en los próximos 30 días.')}</li>`;
  const readyPts = all.filter(c => c.points >= S.reward_goal).map(c => li(c, `${c.points} ${tr('points', 'puntos')}`, smsBtn(c, textReward(c))));
  const readySt = stampOn() ? all.filter(c => (c.stamps || 0) >= S.stamp_goal).map(c => li(c, `${esc(S.stamp_reward)} ${tr('ready', 'lista')}`, smsBtn(c, L(c, `Hi ${first(c)}, good news from ${S.name}: your next oil change is on us (${S.stamp_reward})! Your card: ${cardUrl(c)}`,
    `Hola ${first(c)}, buenas noticias de ${S.name}: ¡su próximo cambio de aceite va por nuestra cuenta (${P(c, S.stamp_reward, S.stamp_reward_es)})! Su tarjeta: ${cardUrl(c)}`)))) : [];
  $('ready').innerHTML = readyPts.concat(readySt).join('') || `<li class="muted">${tr('No unclaimed rewards.', 'No hay recompensas sin usar.')}</li>`;
  const weekAgo = Date.now() - 7 * DAY, seen = new Set();
  const revs = recent.filter(a => a.kind === 'earn' && new Date(a.created_at).getTime() >= weekAgo).sort((a, b) => new Date(b.created_at) - new Date(a.created_at))
    .map(a => C.get(a.customer_id)).filter(c => c && !seen.has(c.id) && seen.add(c.id));
  if (!S.review_url) { $('reviewHint').innerHTML = tr('Add your Google review link in <a href="#program">Program</a> to send review requests in one tap.', 'Agregue su enlace de reseñas de Google en <a href="#program">Programa</a> para pedir reseñas con un toque.'); $('reviews').innerHTML = ''; }
  else { $('reviewHint').textContent = tr('Customers who came in during the last 7 days.', 'Clientes que vinieron en los últimos 7 días.'); $('reviews').innerHTML = revs.slice(0, 10).map(c => li(c, tr('last visit ', 'última visita ') + fmtD(c.last_visit_at), smsBtn(c, textReview(c), tr('Ask', 'Pedir')))).join('') || `<li class="muted">${tr('No visits in the last 7 days.', 'No hubo visitas en los últimos 7 días.')}</li>`; }
  const m = new Date().getMonth();
  $('bdays').innerHTML = all.filter(c => c.birthday && parseD(c.birthday).getMonth() === m).sort((a, b) => parseD(a.birthday).getDate() - parseD(b.birthday).getDate())
    .map(c => li(c, fmtD(c.birthday).replace(/,? \d{4}$/, ''), smsBtn(c, textBday(c)))).join('') || `<li class="muted">${tr('No birthdays on file this month.', 'No hay cumpleaños registrados este mes.')}</li>`;
}
$('v-dashboard').addEventListener('click', e => { const b = e.target.closest('[data-open]'); if (b) { location.hash = 'desk'; select(b.dataset.open); } });
$('v-dashboard').addEventListener('click', async e => {
  const b = e.target.closest('[data-remind]'); if (!b) return;
  const c = C.get(b.dataset.remind);
  const { data, error } = await (busy(b, true, tr('Sending…', 'Enviando…')), sb.rpc('remind_now', { p_customer: b.dataset.remind }));
  busy(b, false);
  if (error) return toast(friendly(error));
  const how = [data.emailed && tr('email', 'correo'), data.pushed && tr('phone notification', 'notificación')].filter(Boolean).join(tr(' and ', ' y '));
  toast(how ? tr(`Reminder sent to ${first(c)} by ${how}`, `Recordatorio enviado a ${first(c)} por ${how}`)
    : tr(`${first(c)} has no email or notifications on. Use Text instead.`, `${first(c)} no tiene correo ni notificaciones. Use Texto.`));
  refreshDue();
});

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
  $('posterLink').href = 'poster.html?s=' + encodeURIComponent(S.slug); $('posterEs').href = 'poster.html?s=' + encodeURIComponent(S.slug) + '&lang=es';
  const map = { pReview: 'review_url', pShop: 'name', pPrefix: 'code_prefix', pRate: 'points_per_dollar', pBonus: 'signup_bonus', pPhone: 'phone', pAddr: 'address', pBook: 'booking_url' };
  for (const id in map) { if (document.activeElement !== $(id)) $(id).value = S[map[id]] ?? ''; $(id).disabled = !isOwner; }
  $('pBtn').hidden = !isOwner;
  $('findOnMaps').href = Extras.mapsLink(S.name, S.address);
  $('copyJoin').onclick = async () => { try { await navigator.clipboard.writeText(joinUrl(S.slug)); toast(tr('Link copied', 'Enlace copiado')); } catch (_) { toast(joinUrl(S.slug)); } };
  if (document.activeElement?.closest?.('#oilForm') == null) {
    $('oStamp').checked = !!S.stamp_on; $('oGoal').value = S.stamp_goal ?? 5; $('oReward').value = S.stamp_reward || 'Free oil change';
    $('oRemind').checked = !!S.reminders_on; $('oOffer').value = S.reminder_offer || '';
    $('oAgain1').value = S.remind_again1 ?? 7; $('oAgain2').value = S.remind_again2 ?? 30;
    $('oRewardEs').value = S.stamp_reward_es || ''; $('oOfferEs').value = S.reminder_offer_es || '';
    renderRules();
    if (!document.activeElement?.closest?.('#tiers')) renderTiers();
  }
  $('oilForm').querySelectorAll('input').forEach(i => i.disabled = !isOwner); $('oBtn').hidden = !isOwner; $('oTest').hidden = !isOwner;
  updateEarnForm();
  $('progNote').textContent = isOwner ? tr('How points work at your shop. Changes show on every card right away.', 'Cómo funcionan los puntos en su taller. Los cambios aparecen en cada tarjeta al instante.') : tr('Only the owner can change the program.', 'Solo el dueño puede cambiar el programa.');
}
$('progForm').addEventListener('submit', async e => {
  e.preventDefault(); const btn = $('pBtn');
  if ($('pReview').value.trim() && !Extras.safeHttps($('pReview').value.trim())) return toast(tr('The review link should start with https://', 'El enlace de reseñas debe empezar con https://'));
  if ($('pBook').value.trim() && !Extras.safeHttps($('pBook').value.trim())) return toast(tr('The booking link should start with https://', 'El enlace para reservar debe empezar con https://'));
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
  S = fresh.data || data; shop.name = S.name; applySettings(); renderDetail(); renderGetStarted(); toast(tr('Program saved', 'Programa guardado'));
});
function renderTiers() {
  const tl = tiersList();
  $('tiers').innerHTML = tl.map(t => tierRow(t)).join('');
  $('addTier').hidden = !isOwner;
}
const tierRow = t => `<div class="tier" data-id="${esc(t.id || '')}">
    <input class="tPts" type="number" min="1" step="1" value="${esc(t.points || '')}" placeholder="${tr('Points', 'Puntos')}" aria-label="${tr('Points', 'Puntos')}" ${isOwner ? '' : 'disabled'}>
    <input class="tTitle" maxlength="80" value="${esc(t.title || '')}" placeholder="${tr('Reward, e.g. Free oil change', 'Recompensa, ej. cambio de aceite gratis')}" aria-label="${tr('Reward', 'Recompensa')}" ${isOwner ? '' : 'disabled'}>
    ${isOwner ? `<button type="button" class="alt tDel" aria-label="${tr('Remove this reward', 'Quitar esta recompensa')}">✕</button>` : ''}
    <input class="tEs" maxlength="80" value="${esc(t.title_es || '')}" placeholder="${tr('In Spanish (optional), e.g. Cambio de aceite gratis', 'En español (opcional), ej. Cambio de aceite gratis')}" aria-label="${tr('Reward in Spanish', 'Recompensa en español')}" ${isOwner ? '' : 'disabled'}></div>`;
$('addTier').addEventListener('click', () => { $('tiers').insertAdjacentHTML('beforeend', tierRow({})); $('tiers').lastElementChild.querySelector('.tPts').focus(); });
$('tiers').addEventListener('click', e => {
  if (!e.target.classList.contains('tDel')) return;
  if ($('tiers').children.length <= 1) return toast(tr('Keep at least one reward', 'Deje al menos una recompensa'));
  e.target.closest('.tier').remove();
});
function readTiers() {
  const rows = [...document.querySelectorAll('#tiers .tier')].map(el => ({ id: el.dataset.id ? Number(el.dataset.id) : null, points: Math.round(Number(el.querySelector('.tPts').value)), title: el.querySelector('.tTitle').value.trim(), title_es: el.querySelector('.tEs').value.trim() }))
    .filter(r => r.points || r.title);
  if (!rows.length) { toast(tr('Add at least one reward', 'Agregue al menos una recompensa')); return null; }
  if (rows.some(r => !(r.points >= 1) || !r.title)) { toast(tr('Each reward needs points and a description', 'Cada recompensa necesita puntos y una descripción')); return null; }
  return rows;
}
async function saveTiers(rows) {
  const keep = new Set(rows.filter(r => r.id).map(r => r.id));
  for (const r of rows) {
    if (!r.id) { const { error } = await sb.from('reward_tiers').insert({ shop_id: shop.id, points: r.points, title: r.title, title_es: r.title_es }); if (error) throw error; continue; }
    const old = TIERS.find(t => t.id === r.id);
    if (old && old.points === r.points && old.title === r.title && (old.title_es || '') === r.title_es) continue;
    const { error } = await sb.from('reward_tiers').update({ points: r.points, title: r.title, title_es: r.title_es }).eq('id', r.id); if (error) throw error;
  }
  for (const t of TIERS) if (t.id && !keep.has(t.id)) { const { error } = await sb.from('reward_tiers').delete().eq('id', t.id); if (error) throw error; }
  const { data } = await sb.from('reward_tiers').select('*').eq('shop_id', shop.id).order('points', { ascending: true });
  TIERS = data || TIERS;
}
const RULE_ORDER = ['Oil change','Inspection','Tires','Brakes','Alignment','Battery','A/C','Transmission'];
const RULE_NAME = { 'Tires': 'Tire rotation', 'Brakes': 'Brake check', 'Alignment': 'Alignment check', 'Battery': 'Battery check', 'A/C': 'A/C service', 'Transmission': 'Transmission service' };
const RULE_NAME_ES = { 'Oil change': 'Cambio de aceite', 'Inspection': 'Inspección', 'Tires': 'Rotación de llantas', 'Brakes': 'Revisión de frenos', 'Alignment': 'Revisión de alineación', 'Battery': 'Revisión de batería', 'A/C': 'Servicio de aire acondicionado', 'Transmission': 'Servicio de transmisión' };
function ruleName(s) { return tr(RULE_NAME[s] || s, RULE_NAME_ES[s] || svcName(s)); }
function renderRules() {
  const rows = RULE_ORDER.map(s => ruleFor(s) || { service: s, remind: false, months: 6, message: '', message_es: '' });
  $('rules').innerHTML = rows.map(r => `<div class="rule${r.remind ? '' : ' off'}" data-svc="${esc(r.service)}">
      <label class="rname"><input type="checkbox" class="rOn" ${r.remind ? 'checked' : ''} ${isOwner ? '' : 'disabled'}> ${esc(ruleName(r.service))}</label>
      <label class="rmon">${tr('every', 'cada')} <input type="number" class="rMonths" min="1" max="60" step="1" value="${esc(r.months)}" ${isOwner ? '' : 'disabled'}> ${tr('months', 'meses')}</label>
      <label class="rmsg"><input class="rMsg" maxlength="200" placeholder="${tr('Custom message (optional)', 'Mensaje propio (opcional)')}" value="${esc(r.message || '')}" ${isOwner ? '' : 'disabled'}></label>
      <label class="rmsg"><input class="rMsgEs" maxlength="200" placeholder="${tr('Custom message in Spanish (optional)', 'Mensaje propio en español (opcional)')}" value="${esc(r.message_es || '')}" ${isOwner ? '' : 'disabled'}></label></div>`).join('');
  $('oTestSvc').innerHTML = RULE_ORDER.map(s => `<option value="${esc(s)}">${esc(ruleName(s))}</option>`).join('');
}
$('rules').addEventListener('change', e => { if (e.target.classList.contains('rOn')) e.target.closest('.rule').classList.toggle('off', !e.target.checked); });
async function saveRules() {
  const out = [];
  for (const el of document.querySelectorAll('#rules .rule')) {
    const v = { remind: el.querySelector('.rOn').checked, months: Math.min(60, Math.max(1, Math.round(Number(el.querySelector('.rMonths').value) || 6))), message: el.querySelector('.rMsg').value.trim().slice(0, 200), message_es: el.querySelector('.rMsgEs').value.trim().slice(0, 200) };
    const old = ruleFor(el.dataset.svc);
    if (old && old.remind === v.remind && old.months === v.months && (old.message || '') === v.message && (old.message_es || '') === v.message_es) { out.push(old); continue; }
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
    reminders_on: $('oRemind').checked, reminder_offer: $('oOffer').value.trim(),
    remind_again1: Math.max(0, Math.min(180, Math.round(Number($('oAgain1').value) || 0))), remind_again2: Math.max(0, Math.min(180, Math.round(Number($('oAgain2').value) || 0))),
    stamp_reward_es: $('oRewardEs').value.trim(), reminder_offer_es: $('oOfferEs').value.trim()
  }).eq('id', shop.id).select().single();
  if (error) { busy(btn, false); return toast(friendly(error)); }
  try { await saveRules(); } catch (err) { busy(btn, false); return toast(friendly(err)); }
  busy(btn, false);
  S = data; applySettings(); renderDetail(); updateEarnForm(); toast(data.reminders_on ? tr('Saved. Reminders are on.', 'Guardado. Los recordatorios están activados.') : tr('Saved', 'Guardado'));
});
$('oTest').addEventListener('click', async () => {
  const to = await rpc('send_test_reminder', { p_shop: shop.id, p_service: $('oTestSvc').value || 'Oil change' }, $('oTest'));
  if (to) { $('oMsg').textContent = tr('Sent to ' + to + '. Check spam too.', 'Enviado a ' + to + '. Revise también el spam.'); toast(tr('Sample sent to ', 'Muestra enviada a ') + to); }
});
async function loadTeam() {
  const { data } = await sb.from('members').select('*').eq('shop_id', shop.id).order('created_at');
  $('team').innerHTML = (data || []).map(s => `<li><span><b>${esc(s.name || s.email)}</b><br><span class="muted small">${s.name ? esc(s.email) + ' · ' : ''}${s.role === 'owner' ? tr('owner', 'dueño') : tr('staff', 'personal')}</span></span>
    ${s.user_id === me.id ? '' : `<button class="alt" data-rm="${esc(s.user_id)}">${tr('Remove', 'Quitar')}</button>`}</li>`).join('');
}
$('teamForm').addEventListener('submit', async e => {
  e.preventDefault();
  busy(e.submitter, true);
  const { error } = await sb.rpc('add_staff', { p_shop: shop.id, p_email: $('tEmail').value, p_name: $('tName').value });
  busy(e.submitter, false);
  if (error) return toast(friendly(error));
  e.target.reset(); toast(tr('Added to team', 'Agregado al equipo')); loadTeam();
});
$('team').addEventListener('click', async e => {
  const id = e.target.dataset.rm; if (!id) return;
  const { error } = await sb.from('members').delete().eq('shop_id', shop.id).eq('user_id', id);
  if (error) toast(friendly(error)); else { toast(tr('Removed from team', 'Quitado del equipo')); loadTeam(); }
});



/* ---------- card design (owners) ---------- */
const THEME_ES = { classic: ['Clásico', 'Franja a cuadros'], racing: ['Franjas de carrera', 'Dos franjas'], carbon: ['Fibra de carbono', 'Tejido oscuro'], checkered: ['Bandera a cuadros', 'Línea de meta'],
  tread: ['Huella de llanta', 'Banda de huella'], blueprint: ['Plano', 'Dibujo del taller'], steel: ['Acero cepillado', 'Acabado metálico'] };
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
  $('logoBox').innerHTML = logo ? `<img src="${esc(logo)}" alt="Logo">` : tr('No logo', 'Sin logo');
  $('logoRemove').hidden = !logo; $('logoPick').textContent = logo ? tr('Change logo', 'Cambiar logo') : tr('Upload logo', 'Subir logo');
  $('themes').innerHTML = Shop.THEMES.map(([id, name, sub]) => [id, tr(name, (THEME_ES[id] || [])[0] || name), tr(sub, (THEME_ES[id] || [])[1] || sub)]).map(([id, name, sub]) => `<label><input type="radio" name="cardTheme" value="${id}"${id === D.theme ? ' checked' : ''}>
    <span class="sw lcard t-${id}${id === 'steel' || (id !== 'carbon' && lumLight(D.color)) ? ' lc-light' : ''}" style="--c:${esc(D.color)};min-height:0;padding:0;box-shadow:none;border-radius:9px;max-width:none"><span class="stripe"></span></span>${esc(name)}<br><span class="small muted" style="font-weight:400">${esc(sub)}</span></label>`).join('');
  const custom = !SWATCHES.includes(D.color.toLowerCase());
  $('swatches').innerHTML = SWATCHES.map(c => `<button type="button" data-c="${c}" style="background:${c}" aria-label="Color ${c}" aria-pressed="${c === D.color.toLowerCase()}"></button>`).join('')
    + `<input type="color" id="colorCustom" value="${esc(D.color)}" aria-label="Pick any color"${custom ? ' style="box-shadow:0 0 0 3px var(--ink)"' : ''}>`;
  $('designPreview').innerHTML = Shop.cardHTML({ shop: S.name, logo, theme: D.theme, color: D.color, name: tr('Sample Customer', 'Cliente de muestra'), code: (S.code_prefix || 'BB') + '-12345',
    points: Math.round(S.reward_goal * .64), goal: S.reward_goal, reward: Shop.pick(S.reward_text, S.reward_text_es), qr: Shop.qrSvg('PREVIEW') });
  $('designSave').disabled = !designDirty;
}
const lumLight = hex => { const n = parseInt(Shop.okColor(hex).slice(1), 16), f = v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }; return .2126 * f(n >> 16) + .7152 * f(n >> 8 & 255) + .0722 * f(n & 255) > .45; };
function designChange(p) { Object.assign(D, p); designDirty = true; $('designMsg').textContent = tr('Not saved yet', 'Aún sin guardar'); renderDesign(); }
$('themes').addEventListener('change', e => { if (e.target.name === 'cardTheme') designChange({ theme: e.target.value }); });
$('swatches').addEventListener('click', e => { const b = e.target.closest('[data-c]'); if (b) designChange({ color: b.dataset.c }); });
$('swatches').addEventListener('input', e => { if (e.target.id === 'colorCustom') { D.color = e.target.value; designDirty = true; $('designMsg').textContent = tr('Not saved yet', 'Aún sin guardar'); $('designPreview').innerHTML = ''; renderDesign(); } });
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
    if (up.error) { busy(btn, false); return toast(tr('Logo upload failed: ', 'No se pudo subir el logo: ') + friendly(up.error)); }
    logo = sb.storage.from('logos').getPublicUrl(path).data.publicUrl;
  }
  const { data, error } = await sb.from('shops').update({ card_theme: D.theme, card_color: Shop.okColor(D.color), logo_url: logo }).eq('id', shop.id).select().single();
  busy(btn, false);
  if (error) return toast(friendly(error));
  S = data; if (D.preview) URL.revokeObjectURL(D.preview);
  designDirty = false; loadDesign(true); $('designMsg').textContent = tr('Saved. Customer cards update right away.', 'Guardado. Las tarjetas de los clientes se actualizan al instante.'); toast(tr('Card design saved', 'Diseño guardado'));
});

/* ---------- getting started (owners) ---------- */
function renderGetStarted() {
  const box = $('getStarted');
  if (!S || !isOwner) { box.hidden = true; return; }
  let hide = false, poster = false;
  try { hide = localStorage.getItem('bbGsHide:' + S.id) === '1'; poster = localStorage.getItem('bbPoster:' + S.id) === '1'; } catch (_) {}
  const steps = [
    [tr('Set your rewards', 'Fije sus recompensas'), tr('Points per dollar, the reward and the sign-up bonus.', 'Puntos por dólar, la recompensa y el bono por unirse.'), S.reward_text !== '$25 off your next service' || Number(S.points_per_dollar) !== 1 || S.reward_goal !== 500 || !!S.address, '#program', tr('Program', 'Programa')],
    [tr('Add your shop address', 'Agregue la dirección del taller'), tr('Shows on cards with a Directions link.', 'Aparece en las tarjetas con un enlace «Cómo llegar».'), !!S.address, '#program', tr('Add', 'Agregar')],
    [tr('Add your Google review link', 'Agregue su enlace de reseñas de Google'), tr('Lets you ask for reviews in one tap.', 'Le permite pedir reseñas con un toque.'), !!S.review_url, '#program', tr('Add', 'Agregar')],
    [tr('Print your counter poster', 'Imprima su cartel del mostrador'), tr('Customers scan it to join.', 'Los clientes lo escanean para unirse.'), poster, 'poster.html?s=' + encodeURIComponent(S.slug), tr('Print', 'Imprimir')],
    [tr('Sign up your first customer', 'Registre a su primer cliente'), tr('Use "Add a new customer" below, or scan the poster yourself.', 'Use «Agregar cliente nuevo» abajo, o escanee el cartel usted mismo.'), C.size > 0, '', '']
  ];
  const done = steps.filter(s => s[2]).length;
  if (hide || done === steps.length) { box.hidden = true; return; }
  box.innerHTML = `<div class="row" style="justify-content:space-between;align-items:center"><h3>${tr('Get ' + esc(S.name) + ' ready', 'Prepare ' + esc(S.name))}</h3><button type="button" class="alt" id="gsHide" style="min-height:36px;padding:0 12px;font-size:14px">${tr('Hide', 'Ocultar')}</button></div>
    <p class="muted small">${tr(`${done} of ${steps.length} done. About 10 minutes in total.`, `${done} de ${steps.length} listos. Unos 10 minutos en total.`)}</p>
    <div class="bar"><i style="width:${done / steps.length * 100}%"></i></div>
    <ol>${steps.map(([t, d, ok, href, label]) => `<li class="${ok ? 'done' : ''}"><span class="tick">${ok ? '\u2713' : ''}</span><b>${esc(t)}<br><span class="small muted" style="font-weight:400;text-decoration:none">${esc(d)}</span></b>${!ok && href ? `<a class="btn alt" href="${esc(href)}"${href.startsWith('poster') ? ' target="_blank" rel="noopener" data-poster' : ''}>${esc(label)}</a>` : ''}</li>`).join('')}</ol>`;
  box.hidden = false;
  $('gsHide').onclick = () => { try { localStorage.setItem('bbGsHide:' + S.id, '1'); } catch (_) {} box.hidden = true; };
  const pl = box.querySelector('[data-poster]');
  if (pl) pl.addEventListener('click', () => { try { localStorage.setItem('bbPoster:' + S.id, '1'); } catch (_) {} setTimeout(renderGetStarted, 500); });
}

/* ---------- boot ---------- */
Shop.initLang('bbStaffLang'); Shop.langSwitch($('langSw'));
document.addEventListener('bb:lang', () => {
  if (!me) setAuthMode(signupMode);
  if (shop && me) { renderTrial(); $('whoName').textContent = me.email + (isOwner ? tr(' · owner', ' · dueño') : ''); }
  if (S) { applySettings(); renderRules(); renderTiers(); renderDesign(); renderList(); renderChips(); updateEarnForm(); renderDetail(); renderGetStarted(); }
  if (location.hash === '#dashboard') renderDash();
  if (location.hash === '#campaigns') renderCamp();
  if (sel) drawOffers();
});
Shop.installBar(document.querySelector('main'), { key: 'app', text: tr('Install BayBack on this device so the counter app opens in one tap.', 'Instale BayBack en este equipo para abrir la app del mostrador con un toque.') });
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
const expTxt = d => d ? tr(' · good through ', ' · válido hasta el ') + fmtD(d) : '';
function drawOffers() {
  $('offBox').hidden = !OFFERS.length;
  $('offBtns').innerHTML = OFFERS.map(o => `<button type="button" class="red" data-offer="${esc(o.id)}"><span>${tr('Use coupon: ', 'Usar cupón: ')}${esc(o.title)}</span><small>${o.code ? tr('Code ', 'Código ') + esc(o.code) : tr('Coupon', 'Cupón')}${esc(expTxt(o.expires_on))}</small></button>`).join('');
}
async function loadOffers(c) {
  OFFERS = []; drawOffers();
  const { data } = await sb.rpc('customer_offers_list', { p_customer: c.id });
  if (sel === c.id) { OFFERS = data || []; drawOffers(); }
}
$('offBtns').addEventListener('click', async e => {
  const b = e.target.closest('button[data-offer]'); const c = C.get(sel); if (!b || !c) return;
  const o = OFFERS.find(x => String(x.id) === b.dataset.offer); if (!o) return;
  if (b.dataset.armed !== '1') { b.dataset.armed = '1'; b.querySelector('span').textContent = tr('Tap again to use ', 'Toque otra vez para usar ') + o.title; setTimeout(() => { if (b.isConnected) { b.dataset.armed = ''; b.querySelector('span').textContent = tr('Use coupon: ', 'Usar cupón: ') + o.title; } }, 4000); return; }
  const left = await rpc('use_offer', { p_offer: o.id }, b);
  if (left) { OFFERS = left; drawOffers(); toast(tr('Coupon used: ', 'Cupón usado: ') + o.title); }
});

/* ---------- campaigns ---------- */
const AUD = { all: 'Everyone', away: 'Not seen in', due: 'Service due soon', birthday: 'Birthdays this month', new: 'New members' };
const AUD_ES = { all: 'Todos', away: 'Sin venir en', due: 'Servicio por vencer', birthday: 'Cumpleaños del mes', new: 'Miembros nuevos' };
const IDEAS = {
  oil: ['$15 off any oil change', 'Good for the next two weeks. Just show this at the counter.', 'OIL15', 14, '$15 de descuento en cualquier cambio de aceite', 'Válido las próximas dos semanas. Solo muéstrelo en el mostrador.'],
  back: ["We miss you! 10% off your next visit", "It's been a while. Come back and we'll take 10% off any service.", 'MISSYOU', 30, '¡Lo extrañamos! 10% de descuento en su próxima visita', 'Hace tiempo que no lo vemos. Regrese y le descontamos 10% en cualquier servicio.'],
  bday: ['Happy birthday! $20 off any service', 'Our gift to you this month.', 'BDAY20', 31, '¡Feliz cumpleaños! $20 de descuento en cualquier servicio', 'Nuestro regalo para usted este mes.'],
  season: ['Free winter check with any service', 'Battery, tires, wipers and fluids checked free.', 'WINTER', 30, 'Revisión de invierno gratis con cualquier servicio', 'Le revisamos gratis la batería, las llantas, las plumillas y los fluidos.']
};
let campTimer = 0;
function campAud() { return $('cAud').value; }
async function countCamp() {
  $('cDaysL').hidden = campAud() !== 'away';
  if (!shop || !isOwner) return;
  $('cCount').textContent = tr('Counting…', 'Contando…');
  const { data, error } = await sb.rpc('campaign_preview', { p_shop: shop.id, p_audience: campAud(), p_days: +$('cDays').value });
  if (error) { $('cCount').textContent = friendly(error); return; }
  $('cCount').innerHTML = tr(`<b>${data.total} customer${data.total == 1 ? '' : 's'}</b> in this group: ${data.email} by email, ${data.push} by phone notification${data.text_only ? `, ${data.text_only} you can text yourself` : ''}. Everyone gets it on their card.`,
    `<b>${data.total} cliente${data.total == 1 ? '' : 's'}</b> en este grupo: ${data.email} por correo, ${data.push} por notificación${data.text_only ? `, ${data.text_only} a quienes puede enviar texto usted mismo` : ''}. Todos lo reciben en su tarjeta.`);
}
['cAud', 'cDays'].forEach(id => $(id).addEventListener('change', countCamp));
$('cIdeas').addEventListener('click', e => {
  const b = e.target.closest('[data-idea]'); if (!b) return; const [t, d, code, days, te, de] = IDEAS[b.dataset.idea];
  $('cTitle').value = t; $('cBody').value = d; $('cCode').value = code; $('cTitleEs').value = te; $('cBodyEs').value = de; $('cExp').value = localDate(new Date(Date.now() + days * 864e5));
  if (b.dataset.idea === 'back') $('cAud').value = 'away'; if (b.dataset.idea === 'bday') $('cAud').value = 'birthday'; countCamp();
});
async function renderCamp() {
  if (!shop) return;
  renderAuto();
  if (!isOwner) { $('campList').innerHTML = `<li class="muted">${tr('Only the shop owner can send campaigns.', 'Solo el dueño del taller puede enviar campañas.')}</li>`; return; }
  countCamp();
  const { data } = await sb.rpc('campaign_stats', { p_shop: shop.id });
  const list = data || [];
  $('campList').innerHTML = list.length ? list.map(k => `<li><span><b>${esc(k.title)}</b>${k.code ? ' · ' + esc(k.code) : ''}<br><span class="muted small">${fmtD(k.created_at)} · ${esc(tr(AUD[k.audience], AUD_ES[k.audience]) || k.audience)}${k.audience === 'away' ? ' ' + k.away_days + tr(' days', ' días') : ''}${esc(expTxt(k.expires_on))}</span><br>
    <span class="small">${tr(`${k.recipients} customers · ${k.emailed} emailed · ${k.pushed} notified · <b>${k.used} used</b>`, `${k.recipients} clientes · ${k.emailed} por correo · ${k.pushed} notificados · <b>${k.used} usados</b>`)}</span></span>
    <button type="button" class="alt" style="min-height:38px" data-texts="${esc(k.id)}">${tr('Texts', 'Textos')}</button></li>`).join('') : `<li class="muted">${tr('Nothing sent yet.', 'Nada enviado todavía.')}</li>`;
}
$('campList').addEventListener('click', async e => {
  const b = e.target.closest('[data-texts]'); if (!b) return;
  const { data: k } = await sb.from('campaigns').select('*').eq('id', b.dataset.texts).single();
  const { data, error } = await sb.rpc('campaign_text_list', { p_campaign: +b.dataset.texts });
  if (error) return toast(friendly(error));
  $('campTexts').hidden = false;
  $('campTextList').innerHTML = (data || []).length ? data.map(c => `<li><span>${esc(c.name)}<br><span class="muted small">${esc(c.phone)}</span></span>${smsBtn({ ...c, texts_ok: true }, campText(c, k))}</li>`).join('') : `<li class="muted">${tr('No one to text. Everyone in this campaign got an email or notification.', 'No hay a quién enviar texto. Todos en esta campaña recibieron correo o notificación.')}</li>`;
  $('campTexts').scrollIntoView({ behavior: 'smooth', block: 'nearest' });
});
const campText = (c, k) => L(c, `Hi ${first(c)}, a special from ${S.name}: ${k.title}${k.code ? ' (code ' + k.code + ')' : ''}${k.expires_on ? ', good through ' + fmtFor(c, k.expires_on) : ''}. It's on your card: ${cardUrl(c)}`,
  `Hola ${first(c)}, una oferta especial de ${S.name}: ${P(c, k.title, k.title_es)}${k.code ? ' (código ' + k.code + ')' : ''}${k.expires_on ? ', válida hasta el ' + fmtFor(c, k.expires_on) : ''}. Está en su tarjeta: ${cardUrl(c)}`);
$('campForm').addEventListener('submit', async e => {
  e.preventDefault();
  if (!$('cEmail').checked && !$('cPush').checked && !confirm(tr('No email or notification is picked. Save it only on cards?', 'No eligió correo ni notificación. ¿Guardarla solo en las tarjetas?'))) return;
  const n = await rpc('create_campaign', { p_shop: shop.id, p_title: $('cTitle').value.trim(), p_body: $('cBody').value.trim(), p_code: $('cCode').value.trim(),
    p_expires: $('cExp').value || null, p_audience: campAud(), p_days: +$('cDays').value, p_email: $('cEmail').checked, p_push: $('cPush').checked, p_title_es: $('cTitleEs').value.trim(), p_body_es: $('cBodyEs').value.trim() }, $('cSend'));
  if (!n) return;
  toast(tr(`Sent to ${n.recipients} customers`, `Enviada a ${n.recipients} clientes`) + (n.recipients ? tr(` (${n.emailed_now} emails now, ${n.pushed} notifications)`, ` (${n.emailed_now} correos ahora, ${n.pushed} notificaciones)`) : ''));
  ['cTitle', 'cBody', 'cCode', 'cExp', 'cTitleEs', 'cBodyEs'].forEach(id => $(id).value = '');
  renderCamp();
});

/* ---------- automatic offers ---------- */
const AUTO_NAME = { away100: 'Not seen in 100 days', away180: 'Not seen in 180 days', away365: 'Not seen in a year', birthday: 'Birthday' };
const AUTO_NAME_ES = { away100: 'Sin venir en 100 días', away180: 'Sin venir en 180 días', away365: 'Sin venir en un año', birthday: 'Cumpleaños' };
async function renderAuto() {
  if (!shop || !isOwner) { $('autoForm').hidden = true; return; }
  $('autoForm').hidden = false;
  const { data, error } = await sb.rpc('auto_offers', { p_shop: shop.id });
  if (error) { $('autoRows').innerHTML = `<p class="muted">${esc(friendly(error))}</p>`; return; }
  $('autoRows').innerHTML = (data || []).map(a => `<div class="auto${a.on ? '' : ' off'}" data-kind="${esc(a.kind)}">
    <label class="check"><input type="checkbox" class="aOn" ${a.on ? 'checked' : ''}> <b>${tr(AUTO_NAME[a.kind], AUTO_NAME_ES[a.kind]) || esc(a.kind)}</b>${a.sent ? `<span class="muted small" style="margin-left:auto">${tr(`${a.sent} sent · ${a.used} used`, `${a.sent} enviados · ${a.used} usados`)}</span>` : ''}</label>
    <div class="form abody">
      <label class="full">${tr('Headline', 'Título')}<input class="aTitle" maxlength="80" required value="${esc(a.title)}"></label>
      <label class="full">${tr('Details', 'Detalles')}<textarea class="aBody" maxlength="400" rows="2">${esc(a.body)}</textarea></label>
      <label class="full">${tr('Headline in Spanish (optional)', 'Título en español (opcional)')}<input class="aTitleEs" maxlength="80" value="${esc(a.title_es || '')}"></label>
      <label class="full">${tr('Details in Spanish (optional)', 'Detalles en español (opcional)')}<textarea class="aBodyEs" maxlength="400" rows="2">${esc(a.body_es || '')}</textarea></label>
      <label>${tr('Coupon code', 'Código del cupón')}<input class="aCode" maxlength="30" value="${esc(a.code)}" style="text-transform:uppercase"></label>
      <label>${tr('Good for (days)', 'Válido por (días)')}<input class="aDays" type="number" min="1" max="365" required value="${esc(a.valid_days)}"></label>
      <label class="check"><input type="checkbox" class="aEmail" ${a.by_email ? 'checked' : ''}> ${tr('Email', 'Correo')}</label>
      <label class="check"><input type="checkbox" class="aPush" ${a.by_push ? 'checked' : ''}> ${tr('Phone notification', 'Notificación al teléfono')}</label>
    </div></div>`).join('');
}
$('autoRows').addEventListener('change', e => { if (e.target.classList.contains('aOn')) e.target.closest('.auto').classList.toggle('off', !e.target.checked); });
$('autoForm').addEventListener('submit', async e => {
  e.preventDefault(); busy($('autoSave'), true);
  let err = null;
  for (const r of document.querySelectorAll('#autoRows .auto')) {
    const v = cls => r.querySelector(cls);
    const { error } = await sb.rpc('save_auto_offer', { p_shop: shop.id, p_kind: r.dataset.kind, p_on: v('.aOn').checked, p_title: v('.aTitle').value.trim(),
      p_body: v('.aBody').value.trim(), p_code: v('.aCode').value.trim(), p_valid_days: +v('.aDays').value, p_email: v('.aEmail').checked, p_push: v('.aPush').checked,
      p_title_es: v('.aTitleEs').value.trim(), p_body_es: v('.aBodyEs').value.trim() });
    if (error) { err = error; break; }
  }
  busy($('autoSave'), false);
  if (err) return toast(friendly(err));
  const on = [...document.querySelectorAll('#autoRows .aOn:checked')].length;
  toast(on ? tr(`Saved. ${on} automatic offer${on > 1 ? 's' : ''} on. They go out each morning.`, `Guardado. ${on} oferta${on > 1 ? 's' : ''} automática${on > 1 ? 's' : ''} activada${on > 1 ? 's' : ''}. Salen cada mañana.`) : tr('Saved. Automatic offers are off.', 'Guardado. Las ofertas automáticas están desactivadas.'));
  renderAuto();
});
}
