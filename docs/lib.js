// Shared helpers for every page.
(function () {
  const cfg = window.SHOP_CONFIG || {};
  const ready = cfg.SUPABASE_URL && !cfg.SUPABASE_URL.includes('YOUR-PROJECT') && cfg.SUPABASE_ANON_KEY && !cfg.SUPABASE_ANON_KEY.includes('YOUR-');
  const sb = ready && window.supabase ? window.supabase.createClient(cfg.SUPABASE_URL, cfg.SUPABASE_ANON_KEY) : null;

  const ERR = {
    name_required: 'Please enter your name.',
    phone_required: 'Please enter a 10-digit phone number.',
    already_member: 'That phone number already has a card. Ask us at the counter and we\u2019ll send you your link.',
    not_enough_points: 'Not enough points for a reward yet.',
    staff_only: 'Your login isn\u2019t on the staff list yet. Ask the owner to add you.',
    owner_only: 'Only the owner can do that.',
    no_such_login: 'No login with that email. Create it first in Supabase > Authentication > Users.',
    bad_amount: 'Enter the invoice total in dollars.',
    no_such_customer: 'That customer no longer exists.',
    shop_not_found: 'We couldn\u2019t find this shop\u2019s rewards program. Check the link or ask at the counter.',
    slug_taken: 'That link name is already taken. Try another.',
    shops_slug_check: 'Link names use 3\u201340 lowercase letters, numbers and dashes.',
    too_many_shops: 'You\u2019ve reached the limit of shops for one account. Contact support.',
    subscription_inactive: 'Your BayBack trial or subscription has ended. Subscribe to keep logging points. Customers can still see their cards.',
    shops_code_prefix_check: 'Card code letters must be 2 or 3 letters, like CT.',
    admin_only: 'Only the BayBack admin can do that.',
    not_logged_in: 'Please sign in again.'
  };
  function friendly(e) {
    const m = (e && (e.message || e.error_description || e.msg)) || String(e || 'Something went wrong');
    for (const k in ERR) if (m.includes(k)) return ERR[k];
    if (/Invalid login/i.test(m)) return 'Wrong email or password.';
    if (/Email not confirmed/i.test(m)) return 'Please confirm your email first. Check your inbox for the link.';
    if (/already registered/i.test(m)) return 'That email already has an account. Sign in instead.';
    if (/Password should be/i.test(m)) return 'Use a password of at least 8 characters.';
    if (/Failed to fetch|NetworkError/i.test(m)) return 'No connection. Check your internet and try again.';
    return m;
  }

  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const money = n => '$' + Number(n || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const parseD = s => s ? new Date(String(s).slice(0, 10) + 'T00:00') : null;
  const fmtD = v => { if (!v) return '\u2014'; const d = typeof v === 'string' && v.length === 10 ? parseD(v) : new Date(v); return d.toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' }); };
  const localDate = (d = new Date()) => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  const digits = s => String(s || '').replace(/\D/g, '');

  function qrSvg(text, cell = 5) {
    try { const q = qrcode(0, 'M'); q.addData(text); q.make(); return q.createSvgTag({ cellSize: cell, margin: 0, scalable: true }); }
    catch (_) { return '<span>' + esc(text) + '</span>'; }
  }
  // Opens the phone's texting app with the message filled in (works on iPhone and Android).
  const smsLink = (phone, body) => 'sms:' + digits(phone) + '?&body=' + encodeURIComponent(body);

  function toast(t) {
    let m = document.getElementById('toast');
    if (!m) { m = document.createElement('div'); m.id = 'toast'; m.setAttribute('role', 'status'); document.body.appendChild(m); }
    m.textContent = t; m.classList.add('on'); clearTimeout(toast.t); toast.t = setTimeout(() => m.classList.remove('on'), 3200);
  }
  function setupNotice(el) {
    el.innerHTML = '<div class="notice"><b>Almost there.</b> Open <code>config.js</code> and paste in your Supabase project URL and anon key. The setup guide (README) walks you through it.</div>';
  }

  const slugify = s => String(s || '').toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '').replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40);
  const cfgGet = k => cfg[k] || '';
  window.Shop = { slugify, cfgGet, sb, ready: !!sb, friendly, esc, money, parseD, fmtD, localDate, digits, qrSvg, smsLink, toast, setupNotice };
})();
