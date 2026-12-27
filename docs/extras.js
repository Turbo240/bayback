// Car picker (year / make / model, or VIN) and address search.
// Car data: NHTSA vPIC (free, no key). Addresses: OpenStreetMap via Photon (free, no key).
(function () {
  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const VPIC = 'https://vpic.nhtsa.dot.gov/api/vehicles/';
  const MAKES = ['Acura','Alfa Romeo','Audi','BMW','Buick','Cadillac','Chevrolet','Chrysler','Dodge','Fiat','Ford','Genesis','GMC','Honda','Hyundai','Infiniti','Isuzu','Jaguar','Jeep','Kia','Land Rover','Lexus','Lincoln','Lucid','Maserati','Mazda','Mercedes-Benz','Mercury','Mini','Mitsubishi','Nissan','Polestar','Pontiac','Porsche','Ram','Rivian','Saab','Saturn','Scion','Subaru','Suzuki','Tesla','Toyota','Volkswagen','Volvo'];
  const titleCase = s => String(s || '').toLowerCase().replace(/\b[a-z]/g, c => c.toUpperCase()).replace(/\bBmw\b/, 'BMW').replace(/\bGmc\b/, 'GMC');
  const modelCache = new Map();
  let uid = 0;

  async function getJSON(url, ms = 8000) {
    const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), ms);
    try { const r = await fetch(url, { signal: ctl.signal }); if (!r.ok) throw new Error(r.status); return await r.json(); }
    finally { clearTimeout(t); }
  }
  async function models(make, year) {
    const key = make.toLowerCase() + '|' + (year || '');
    if (modelCache.has(key)) return modelCache.get(key);
    const url = year ? `${VPIC}GetModelsForMakeYear/make/${encodeURIComponent(make)}/modelyear/${year}?format=json`
                     : `${VPIC}GetModelsForMake/${encodeURIComponent(make)}?format=json`;
    const p = getJSON(url).then(d => [...new Set((d.Results || []).map(r => String(r.Model_Name || '').trim()).filter(Boolean))].sort((a, b) => a.localeCompare(b)))
      .catch(() => []);
    modelCache.set(key, p);
    return p;
  }

  // Turns a plain "Vehicle" text box into Year / Make / Model pickers (+ optional VIN lookup).
  // The original input stays the source of truth and keeps receiving "2017 Honda Civic".
  function enhanceVehicle(input, opts = {}) {
    if (!input || input.dataset.vehicle) return;
    input.dataset.vehicle = '1';
    const id = 'veh' + (++uid), now = new Date().getFullYear() + 1;
    const years = []; for (let y = now; y >= 1981; y--) years.push(y);
    const wrap = document.createElement('div');
    wrap.className = 'veh';
    wrap.innerHTML = `
      ${opts.vin ? `<div class="veh-vin"><input id="${id}v" placeholder="VIN (optional, fills the rest)" maxlength="17" autocapitalize="characters" spellcheck="false" aria-label="VIN"><button type="button" class="alt" id="${id}vb">Look up</button></div>` : ''}
      <div class="veh-row">
        <select id="${id}y" aria-label="Year"><option value="">Year</option>${years.map(y => `<option>${y}</option>`).join('')}</select>
        <input id="${id}m" list="${id}ml" placeholder="Make" aria-label="Make" autocomplete="off">
        <input id="${id}d" list="${id}dl" placeholder="Model" aria-label="Model" autocomplete="off">
      </div>
      <datalist id="${id}ml">${MAKES.map(m => `<option value="${esc(m)}">`).join('')}</datalist>
      <datalist id="${id}dl"></datalist>
      <div class="veh-note small muted" id="${id}n" aria-live="polite"></div>`;
    input.type = 'hidden';
    input.after(wrap);
    const $ = s => wrap.querySelector('#' + id + s);
    const Y = $('y'), M = $('m'), D = $('d'), N = $('n');

    function compose() {
      const v = [Y.value, M.value.trim(), D.value.trim()].filter(Boolean).join(' ');
      if (input.value !== v) { input.value = v; input.dispatchEvent(new Event('input', { bubbles: true })); input.dispatchEvent(new Event('change', { bubbles: true })); }
    }
    let lastKey = '';
    async function loadModels() {
      const make = M.value.trim(); if (make.length < 2) return;
      const key = make + '|' + Y.value; if (key === lastKey) return; lastKey = key;
      const prev = N.textContent; N.textContent = 'Loading models…';
      const list = await models(make, Y.value);
      if (lastKey !== key) return;
      $('dl').innerHTML = list.map(m => `<option value="${esc(m)}">`).join('');
      if (N.textContent === 'Loading models…') N.textContent = list.length ? (/\u2713$/.test(prev) ? prev : '') : (Y.value ? 'No models found for that year. Type it in.' : 'Type the model.');
    }
    Y.addEventListener('change', () => { compose(); loadModels(); });
    M.addEventListener('change', () => { const hit = MAKES.find(x => x.toLowerCase() === M.value.trim().toLowerCase()); if (hit) M.value = hit; compose(); loadModels(); });
    M.addEventListener('input', compose);
    D.addEventListener('input', compose);
    D.addEventListener('focus', loadModels);

    if (opts.vin) {
      const V = $('v'), B = $('vb');
      const lookup = async () => {
        const vin = V.value.trim().toUpperCase();
        if (vin.length !== 17) { N.textContent = 'A VIN is 17 characters.'; return; }
        N.textContent = 'Looking up VIN…'; B.disabled = true;
        try {
          const d = await getJSON(`${VPIC}DecodeVinValues/${encodeURIComponent(vin)}?format=json`);
          const r = (d.Results || [])[0] || {};
          if (!r.Make) { N.textContent = 'Couldn\u2019t read that VIN. Check it, or pick year, make and model.'; return; }
          if (r.ModelYear) Y.value = r.ModelYear;
          M.value = titleCase(r.Make); D.value = r.Model || '';
          lastKey = ''; compose(); loadModels();
          N.textContent = [r.ModelYear, titleCase(r.Make), r.Model, r.Trim, r.DisplacementL ? (Number(r.DisplacementL).toFixed(1) + 'L') : ''].filter(Boolean).join(' ') + ' \u2713';
          input.dataset.vin = vin;
          input.dispatchEvent(new CustomEvent('vin', { detail: vin, bubbles: true }));
        } catch (_) { N.textContent = 'VIN lookup is unavailable right now. Pick year, make and model instead.'; }
        finally { B.disabled = false; }
      };
      B.addEventListener('click', lookup);
      V.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); lookup(); } });
      V.addEventListener('input', () => { V.value = V.value.toUpperCase().replace(/[^A-HJ-NPR-Z0-9]/g, ''); if (V.value.length === 17) lookup(); });
    }
    // Fill the pickers from an existing value ("2017 Honda Civic LX").
    function setFrom(v) {
      v = String(v || '').trim();
      const m = v.match(/^(\d{4})\s+(.*)$/); let rest = v;
      Y.value = ''; M.value = ''; D.value = '';
      if (m && Number(m[1]) >= 1950) { Y.value = m[1]; rest = m[2]; }
      const mk = MAKES.slice().sort((a, b) => b.length - a.length).find(x => rest.toLowerCase().startsWith(x.toLowerCase() + ' ') || rest.toLowerCase() === x.toLowerCase());
      if (mk) { M.value = mk; D.value = rest.slice(mk.length).trim(); }
      else { const parts = rest.split(/\s+/); M.value = parts.shift() || ''; D.value = parts.join(' '); }
      lastKey = '';
    }
    setFrom(input.value);
    input._setVehicle = v => { input.value = v || ''; setFrom(v); if ($('v')) $('v').value = ''; N.textContent = ''; };
    input._resetVehicle = () => input._setVehicle('');
  }

  // Address search for a text box. Suggestions come from OpenStreetMap.
  function enhanceAddress(input, opts = {}) {
    if (!input || input.dataset.addr) return;
    input.dataset.addr = '1';
    input.setAttribute('autocomplete', 'off');
    const box = document.createElement('div');
    box.className = 'addr-list'; box.hidden = true; box.setAttribute('role', 'listbox');
    input.parentNode.style.position = 'relative';
    input.after(box);
    let t, seq = 0, items = [], active = -1;
    const fmt = p => {
      const street = [p.housenumber, p.street].filter(Boolean).join(' ') || (p.name || '');
      const city = p.city || p.town || p.village || p.district || p.county || '';
      const state = p.state ? (US[p.state] || p.state) : '';
      return [street, city, [state, p.postcode].filter(Boolean).join(' ')].filter(Boolean).join(', ');
    };
    function render() {
      box.innerHTML = items.map((it, i) => `<button type="button" role="option" data-i="${i}"${i === active ? ' aria-selected="true"' : ''}>${esc(it.label)}<span>${esc(it.sub)}</span></button>`).join('')
        + (items.length ? '<div class="addr-credit">© OpenStreetMap</div>' : '');
      box.hidden = !items.length;
    }
    function pick(i) {
      const it = items[i]; if (!it) return;
      input.value = it.label; items = []; render();
      input.dispatchEvent(new Event('input', { bubbles: true }));
      if (opts.onPick) opts.onPick(it);
    }
    input.addEventListener('input', e => {
      if (!e.isTrusted) return;
      clearTimeout(t); const q = input.value.trim();
      if (q.length < 4) { items = []; render(); return; }
      t = setTimeout(async () => {
        const my = ++seq;
        try {
          const d = await getJSON('https://photon.komoot.io/api/?limit=6&lang=en&q=' + encodeURIComponent(q), 6000);
          if (my !== seq) return;
          items = (d.features || []).map(f => {
            const p = f.properties || {};
            return { label: fmt(p), sub: [p.name && p.name !== p.street ? p.name : '', p.country].filter(Boolean).join(' · '), lat: f.geometry?.coordinates?.[1], lon: f.geometry?.coordinates?.[0] };
          }).filter(x => x.label && /\d/.test(x.label.split(',')[0]));
          active = -1; render();
        } catch (_) { /* suggestions are optional */ }
      }, 350);
    });
    input.addEventListener('keydown', e => {
      if (box.hidden) return;
      if (e.key === 'ArrowDown') { active = Math.min(items.length - 1, active + 1); render(); e.preventDefault(); }
      else if (e.key === 'ArrowUp') { active = Math.max(0, active - 1); render(); e.preventDefault(); }
      else if (e.key === 'Enter' && active >= 0) { pick(active); e.preventDefault(); }
      else if (e.key === 'Escape') { items = []; render(); }
    });
    box.addEventListener('mousedown', e => e.preventDefault());
    box.addEventListener('click', e => { const b = e.target.closest('[data-i]'); if (b) pick(Number(b.dataset.i)); });
    input.addEventListener('blur', () => setTimeout(() => { items = []; render(); }, 150));
  }
  const US = { Alabama:'AL',Alaska:'AK',Arizona:'AZ',Arkansas:'AR',California:'CA',Colorado:'CO',Connecticut:'CT',Delaware:'DE','District of Columbia':'DC',Florida:'FL',Georgia:'GA',Hawaii:'HI',Idaho:'ID',Illinois:'IL',Indiana:'IN',Iowa:'IA',Kansas:'KS',Kentucky:'KY',Louisiana:'LA',Maine:'ME',Maryland:'MD',Massachusetts:'MA',Michigan:'MI',Minnesota:'MN',Mississippi:'MS',Missouri:'MO',Montana:'MT',Nebraska:'NE',Nevada:'NV','New Hampshire':'NH','New Jersey':'NJ','New Mexico':'NM','New York':'NY','North Carolina':'NC','North Dakota':'ND',Ohio:'OH',Oklahoma:'OK',Oregon:'OR',Pennsylvania:'PA','Rhode Island':'RI','South Carolina':'SC','South Dakota':'SD',Tennessee:'TN',Texas:'TX',Utah:'UT',Vermont:'VT',Virginia:'VA',Washington:'WA','West Virginia':'WV',Wisconsin:'WI',Wyoming:'WY' };

  // Links that need no API key.
  const mapsLink = (name, address) => 'https://www.google.com/maps/search/?api=1&query=' + encodeURIComponent([name, address].filter(Boolean).join(', '));
  const safeHttps = u => /^https:\/\/[^\s"'<>]+$/i.test(String(u || '')) ? u : '';

  window.Extras = { enhanceVehicle, enhanceAddress, mapsLink, safeHttps };
})();
