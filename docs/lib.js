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
    bad_auto_kind: 'Something went wrong. Refresh and try again.',
    campaigns_valid_days_check: 'Days must be between 1 and 365.',
    too_many_campaigns: 'That\u2019s 5 campaigns today. Try again tomorrow.',
    expired_date: 'Pick a \u201cgood through\u201d date that\u2019s today or later.',
    offer_used: 'That coupon was already used.',
    offer_expired: 'That coupon has expired.',
    no_such_offer: 'That coupon wasn\u2019t found. Refresh and try again.',
    campaigns_title_check: 'Write a headline (up to 80 characters).',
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
    not_logged_in: 'Please sign in again.',
    card_not_found: 'We couldn\u2019t find that card.',
    bad_email: 'That email doesn\u2019t look right.',
    phone_in_use: 'Another card already uses that phone number. Ask us at the counter.',
    bad_push_endpoint: 'This browser\u2019s notifications aren\u2019t supported.',
    bad_push_keys: 'Couldn\u2019t turn on notifications. Please try again.',
    bad_service: 'Pick the service that was done.',
    not_enough_stamps: 'Not enough oil change stamps yet.',
    too_many_tests: 'That\u2019s a lot of test emails. Try again in an hour.',
    email_not_set_up: 'Automatic emails aren\u2019t switched on for BayBack yet. Contact support.',
    shops_stamp_goal_check: 'Oil changes for the reward must be between 2 and 20.',
    shops_oil_months_check: 'Months between oil changes must be between 1 and 24.',
    shops_reminder_offer_check: 'Keep the offer under 120 characters.'
  };
  function friendly(e) {
    const m = (e && (e.message || e.error_description || e.msg)) || String(e || 'Something went wrong');
    for (const k in ERR) if (m.includes(k)) return ERR[k];
    if (/Invalid login/i.test(m)) return 'Wrong email or password.';
    if (/Email not confirmed/i.test(m)) return 'Please confirm your email first. Check your inbox (and spam folder) for the link.';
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


  // ---------- Card design (shared by the customer card, the Program preview and the poster) ----------
  const THEMES = [
    ['classic', 'Classic', 'Checkered stripe'], ['racing', 'Racing stripes', 'Twin stripes'],
    ['carbon', 'Carbon fiber', 'Dark weave'], ['checkered', 'Checkered flag', 'Finish line'],
    ['tread', 'Tire tread', 'Tread band'], ['blueprint', 'Blueprint', 'Shop drawing'], ['steel', 'Brushed steel', 'Metal finish']
  ];
  const okColor = c => /^#[0-9a-f]{6}$/i.test(c || '') ? c : '#d7262b';
  function lum(hex) { const n = parseInt(okColor(hex).slice(1), 16), f = v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }; return .2126 * f(n >> 16) + .7152 * f(n >> 8 & 255) + .0722 * f(n & 255); }
  // Oil-change stamp row: filled dots for stamps, the last spot is the free one.
  function stampsHTML(n, goal, cls = '') {
    const g = Math.max(2, Number(goal) || 5), k = Math.min(g, Math.max(0, Number(n) || 0));
    let h = ''; for (let i = 0; i < g; i++) h += `<i class="st${i < k ? ' on' : ''}" aria-hidden="true"></i>`;
    return `<span class="stamps ${cls}" role="img" aria-label="${k} of ${g} oil change stamps">${h}<i class="st free" aria-hidden="true">FREE</i></span>`;
  }
  // d: { shop, logo, theme, color, name, code, points, goal, reward, qr(html), stamps, stampGoal, stampReward }
  function cardHTML(d) {
    const theme = THEMES.some(t => t[0] === d.theme) ? d.theme : 'classic', color = okColor(d.color);
    const light = theme === 'steel' || (theme !== 'carbon' && lum(color) > .45);
    const pts = Math.max(0, Number(d.points) || 0), goal = Math.max(1, Number(d.goal) || 500), left = Math.max(0, goal - pts);
    const logo = /^https:\/\/|^blob:|^data:image\//.test(d.logo || '') ? `<img class="lc-logo" src="${esc(d.logo)}" alt="">` : '';
    return `<div class="lcard t-${theme}${light ? ' lc-light' : ''}" style="--c:${color}" aria-label="Rewards card">
      <div class="lc-top">${logo}<div><h3>${esc(d.shop)}</h3><div class="lc-sub">Rewards member</div></div></div>
      <div class="mid"><div><div class="pnum">${pts}</div><div class="lc-sub">points</div></div><div class="qr">${d.qr || ''}</div></div>
      <div class="lc-foot"><div style="display:flex;justify-content:space-between;gap:10px;font-weight:600"><span>${esc(d.name)}</span><span>${esc(d.code)}</span></div>
        <div class="meter"><i style="width:${Math.min(100, pts / goal * 100)}%"></i></div>
        <div class="lc-note">${left ? left.toLocaleString() + ' points to ' + esc(d.reward) : 'Reward ready: ' + esc(d.reward) + '. Mention it at the counter!'}</div>
        ${d.ready && left ? `<div class="lc-note"><b>Ready now:</b> ${esc(d.ready)}</div>` : ''}
        ${d.stampGoal ? `<div class="lc-stamps"><span class="lc-note">Oil changes</span>${stampsHTML(d.stamps, d.stampGoal)}</div>
        <div class="lc-note">${(Number(d.stamps) || 0) >= d.stampGoal ? esc(d.stampReward) + ' ready! Mention it at the counter.' : (d.stampGoal - (Number(d.stamps) || 0)) + ' more to ' + esc(d.stampReward).replace(/^./, m => m.toLowerCase())}</div>` : ''}</div>
      <div class="stripe"></div></div>`;
  }
  // Shrinks a picked image to at most 512px, as PNG (keeps transparency).
  function shrinkImage(file, max = 512) {
    return new Promise((res, rej) => {
      if (!/^image\/(png|jpeg|webp)$/.test(file.type)) return rej(new Error('Please pick a PNG, JPG or WebP image.'));
      const img = new Image(), url = URL.createObjectURL(file);
      img.onload = () => {
        const k = Math.min(1, max / Math.max(img.width, img.height)), w = Math.round(img.width * k), h = Math.round(img.height * k);
        const cv = document.createElement('canvas'); cv.width = w; cv.height = h;
        cv.getContext('2d').drawImage(img, 0, 0, w, h); URL.revokeObjectURL(url);
        cv.toBlob(b => b ? res(b) : rej(new Error('Could not read that image.')), 'image/png');
      };
      img.onerror = () => { URL.revokeObjectURL(url); rej(new Error('Could not read that image.')); };
      img.src = url;
    });
  }

  // ---------- Install as an app ----------
  const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  const isStandalone = () => matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
  let deferred = null;
  addEventListener('beforeinstallprompt', e => { e.preventDefault(); deferred = e; document.dispatchEvent(new Event('bb:installable')); });
  addEventListener('appinstalled', () => { deferred = null; document.querySelectorAll('.install-bar').forEach(b => b.hidden = true); toast('Installed! Look for the icon on your home screen.'); });
  if ('serviceWorker' in navigator && location.protocol === 'https:') addEventListener('load', () => navigator.serviceWorker.register('sw.js').catch(() => {}));
  // opts: { text, key, iosOnly(false), allowIOS(true) }
  function installBar(container, opts = {}) {
    if (!container || isStandalone()) return;
    const key = 'bbInstallHide:' + (opts.key || 'app');
    try { if (Date.now() - Number(localStorage.getItem(key) || 0) < 7 * 864e5) return; } catch (_) {}
    const bar = document.createElement('div');
    bar.className = 'install-bar'; bar.hidden = true;
    bar.innerHTML = `<img src="icon-192.png" alt="" width="40" height="40"><span>${esc(opts.text || 'Install this app for one-tap access.')}</span><button type="button" class="red" data-go>Install</button><button type="button" class="x" data-x aria-label="Not now">\u00d7</button>`;
    container.prepend(bar);
    const show = () => { bar.hidden = false; };
    if (deferred) show();
    document.addEventListener('bb:installable', show);
    if (isIOS && opts.allowIOS !== false) show();
    bar.querySelector('[data-x]').onclick = () => { bar.hidden = true; try { localStorage.setItem(key, String(Date.now())); } catch (_) {} };
    bar.querySelector('[data-go]').onclick = async () => {
      if (deferred) { deferred.prompt(); const r = await deferred.userChoice.catch(() => ({})); deferred = null; if (r.outcome === 'accepted') bar.hidden = true; return; }
      iosHelp();
    };
  }
  function iosHelp() {
    let d = document.getElementById('iosHelp');
    if (!d) {
      d = document.createElement('div'); d.id = 'iosHelp'; d.className = 'sheet'; d.setAttribute('role', 'dialog'); d.setAttribute('aria-modal', 'true');
      d.innerHTML = `<div class="sheet-box"><h3>Add to your home screen</h3>
        <ol><li>Tap the <b>Share</b> button <span class="shr" aria-hidden="true">\u2191</span> at the bottom of Safari.</li>
        <li>Scroll down and tap <b>Add to Home Screen</b>.</li><li>Tap <b>Add</b>.</li></ol>
        <p class="small muted">Using Chrome on iPhone? Tap the share icon at the top right, then <b>Add to Home Screen</b>.</p>
        <button type="button" class="red" style="width:100%">Got it</button></div>`;
      document.body.appendChild(d);
      d.querySelector('button').onclick = () => d.hidden = true;
      d.onclick = e => { if (e.target === d) d.hidden = true; };
    }
    d.hidden = false;
  }
  window.Shop = { cardHTML, stampsHTML, THEMES, okColor, shrinkImage, installBar, isIOS, isStandalone, slugify, cfgGet, sb, ready: !!sb, friendly, esc, money, parseD, fmtD, localDate, digits, qrSvg, smsLink, toast, setupNotice };
})();
