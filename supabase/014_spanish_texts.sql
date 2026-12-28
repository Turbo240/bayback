-- BayBack update 014: Spanish versions of the shop's own texts (rewards, specials, reminder messages).
-- Each text gets an optional Spanish copy. Customers who chose Spanish see it; if it's blank they see the English one.
-- Safe to run more than once.
alter table public.shops add column if not exists reward_text_es    text not null default '' check (length(reward_text_es) <= 80);
alter table public.shops add column if not exists stamp_reward_es   text not null default '' check (length(stamp_reward_es) <= 80);
alter table public.shops add column if not exists reminder_offer_es text not null default '' check (length(reminder_offer_es) <= 200);
grant update (reward_text_es, stamp_reward_es, reminder_offer_es) on public.shops to authenticated;
alter table public.reward_tiers  add column if not exists title_es   text not null default '' check (length(title_es) <= 80);
alter table public.service_rules add column if not exists message_es text not null default '' check (length(message_es) <= 200);
alter table public.campaigns     add column if not exists title_es   text not null default '' check (length(title_es) <= 80);
alter table public.campaigns     add column if not exists body_es    text not null default '' check (length(body_es) <= 400);

-- The Spanish copy when the customer reads Spanish and the shop wrote one; otherwise the English text.
create or replace function public.bb_pick(p_lang text, p_en text, p_es text) returns text
language sql immutable as $$ select case when p_lang = 'es' and trim(coalesce(p_es,'')) <> '' then p_es else p_en end $$;

create or replace function public.bb_tiers(p_shop uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'points', points, 'title', title, 'title_es', title_es) order by points, id), '[]'::json)
  from reward_tiers where shop_id = p_shop
$$;
create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'reward_es', reward_text_es, 'stamp_reward_es', stamp_reward_es, 'bonus', signup_bonus, 'phone', phone, 'address', address,
    'review_url', review_url, 'logo_url', logo_url, 'card_theme', card_theme, 'card_color', card_color,
    'booking_url', booking_url, 'stamp_on', stamp_on, 'stamp_goal', stamp_goal, 'stamp_reward', stamp_reward, 'reminders_on', reminders_on,
    'tiers', bb_tiers(id),
    'open', status <> 'canceled')
  from shops where slug = lower(p_slug)
$$;
create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'stamps', c.stamps, 'vehicle', c.vehicle,
    'phone', c.phone, 'email', c.email, 'texts_ok', c.texts_ok,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'emails_ok', c.emails_ok, 'lang', c.lang, 'has_email', c.email <> '',
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text, 'reward_es', s.reward_text_es, 'stamp_reward_es', s.stamp_reward_es,
                              'rate', s.points_per_dollar, 'phone', s.phone, 'address', s.address, 'review_url', s.review_url,
                              'logo_url', s.logo_url, 'card_theme', s.card_theme, 'card_color', s.card_color,
                              'stamp_on', s.stamp_on, 'stamp_goal', s.stamp_goal, 'stamp_reward', s.stamp_reward,
                              'booking_url', s.booking_url, 'tiers', bb_tiers(s.id)),
    'offers', bb_card_offers(c.id),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, stamps, service, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;
create or replace function public.bb_card_offers(p_customer uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', o.id, 'title', k.title, 'title_es', k.title_es, 'body', k.body, 'body_es', k.body_es, 'code', k.code, 'expires_on', coalesce(o.expires_on, k.expires_on)) order by o.id desc), '[]'::json)
  from customer_offers o join campaigns k on k.id = o.campaign_id
  where o.customer_id = p_customer and o.used_at is null and coalesce(o.expires_on, k.expires_on, current_date) >= current_date
$$;
create or replace function public.bb_service_email(s public.shops, c public.customers, p_service text, p_due date, p_message text, p_test boolean default false)
returns json
language plpgsql stable security definer set search_path = public as $$
declare site text := bb_setting('site_url'); card text; unsub text; col text := coalesce(nullif(s.card_color,''), '#d7262b');
  first text := split_part(trim(c.name), ' ', 1); due text; body text; subj text; logo text := ''; offer text := ''; extra text := '';
  es boolean := c.lang = 'es'; phrase text := case when c.lang = 'es' then bb_svc_es(p_service) else bb_svc_phrase(p_service) end; intro text; book boolean := s.booking_url ~ '^https://';
begin
  card  := site || 'card.html?t=' || c.card_token || case when es then '&lang=es' else '' end;
  unsub := card || '&unsub=1';
  if es then
    due := case when p_due < current_date then 'ya venció' when p_due = current_date then 'vence hoy' else 'vence el ' || bb_fecha(p_due) end;
    subj := case when p_test then '[Prueba] ' else '' end || 'Su ' || phrase || ' ' || due || ' · ' || s.name;
  else
    due := case when p_due < current_date then 'overdue' when p_due = current_date then 'due today'
                else 'due ' || to_char(p_due, 'FMMonth FMDD') end;
    subj := case when p_test then '[Test] ' else '' end || 'Your ' || phrase || ' is ' || due || ' · ' || s.name;
  end if;
  if s.logo_url ~ '^https://' then
    logo := '<img src="' || bb_html(s.logo_url) || '" alt="" width="44" height="44" style="width:44px;height:44px;border-radius:10px;background:#fff;object-fit:contain;vertical-align:middle;margin-right:12px">';
  end if;
  intro := coalesce(nullif(trim(p_message), ''), case when p_service = 'Oil change'
    then bb_t(c.lang, 'Regular oil changes keep your engine healthy and help avoid bigger repairs.', 'Los cambios de aceite regulares mantienen su motor sano y ayudan a evitar reparaciones más grandes.')
    else bb_t(c.lang, 'Staying on schedule keeps your car safe and helps avoid bigger repairs.', 'Mantenerse al día protege su carro y ayuda a evitar reparaciones más grandes.') end);
  if trim(bb_pick(c.lang, s.reminder_offer, s.reminder_offer_es)) <> '' then
    offer := '<div style="margin:0 0 22px;padding:14px 16px;border:2px dashed ' || col || ';border-radius:12px;font-size:16px;font-weight:700">' || bb_html(bb_pick(c.lang, s.reminder_offer, s.reminder_offer_es)) || '</div>';
  end if;
  if p_service = 'Oil change' and s.stamp_on then
    extra := '<p style="font-size:14px;color:#5a6372;margin:0 0 18px">' || bb_t(c.lang, 'Oil change stamps: ', 'Sellos de cambio de aceite: ') || '<b style="color:#16181d">' || least(coalesce(c.stamps,0), s.stamp_goal) || bb_t(c.lang, ' of ', ' de ') || s.stamp_goal ||
      '</b>' || bb_t(c.lang, ' toward ', ' para ') || bb_html(bb_pick(c.lang, s.stamp_reward, s.stamp_reward_es)) || '.</p>';
  end if;
  body := '<div style="background:#f2f3f5;padding:24px 12px;font-family:Arial,Helvetica,sans-serif;color:#16181d">'
    || '<div style="max-width:480px;margin:0 auto;background:#ffffff;border-radius:16px;overflow:hidden">'
    || '<div style="background:' || col || ';color:#ffffff;padding:20px 24px;font-size:20px;font-weight:800">' || logo || bb_html(s.name) || '</div>'
    || '<div style="padding:24px 24px 8px"><h1 style="font-size:22px;margin:0 0 10px">' || case when es then 'Hola ' || bb_html(first) || ', su ' || bb_html(phrase) || ' ' || due else 'Hi ' || bb_html(first) || ', your ' || bb_html(phrase) || ' is ' || due end || '</h1>'
    || '<p style="font-size:16px;line-height:1.5;margin:0 0 18px">' || case when es then 'Es hora de traer su ' || bb_html(coalesce(nullif(c.vehicle,''), 'vehículo')) || '. ' else 'Time to bring your ' || bb_html(coalesce(nullif(c.vehicle,''), 'vehicle')) || ' in. ' end || bb_html(intro) || '</p>'
    || offer || extra
    || case when book then '<a href="' || bb_html(s.booking_url) || '" style="display:inline-block;background:' || col || ';color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 8px 10px 0">' || bb_t(c.lang, 'Book online', 'Reservar en línea') || '</a>' else '' end
    || case when s.phone <> '' then '<a href="tel:' || regexp_replace(s.phone, '[^0-9+]', '', 'g') || '" style="display:inline-block;background:'
         || case when book then '#ffffff;color:#16181d;border:2px solid #16181d' else col || ';color:#ffffff' end
         || ';text-decoration:none;font-weight:700;font-size:16px;padding:12px 22px;border-radius:12px;margin:0 8px 10px 0">' || case when book then bb_t(c.lang, 'Call: ', 'Llamar: ') else bb_t(c.lang, 'Call to book: ', 'Llamar para reservar: ') end || bb_html(s.phone) || '</a>' else '' end
    || '<a href="' || card || '" style="display:inline-block;background:#16181d;color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 0 10px">' || bb_t(c.lang, 'See my rewards card', 'Ver mi tarjeta de recompensas') || '</a>'
    || '</div>'
    || '<div style="padding:16px 24px 22px;font-size:12px;line-height:1.5;color:#5a6372">'
    || bb_html(s.name) || case when s.address <> '' then ' · ' || bb_html(s.address) else '' end
    || '<br>' || bb_t(c.lang, 'You get this because you are a rewards member. ', 'Recibe este correo porque es miembro de recompensas. ') || '<a href="' || unsub || '" style="color:#5a6372">' || bb_t(c.lang, 'Stop these emails', 'Dejar de recibir estos correos') || '</a>.'
    || '<br>' || bb_t(c.lang, 'Sent with BayBack', 'Enviado con BayBack') || '</div></div></div>';
  return json_build_object('subject', subj, 'html', body);
end $$;
create or replace function public.send_due_reminders(p_limit int default 250) returns int
language plpgsql security definer set search_path = public as $$
declare r record; e json; n int := 0; rid bigint; owner_email text;
begin
  for r in
    select c, s, d.service, d.due_date, bb_pick(c.lang, sr.message, sr.message_es) as message
    from customer_due d
    join customers c on c.id = d.customer_id
    join shops s on s.id = d.shop_id
    join service_rules sr on sr.shop_id = d.shop_id and sr.service = d.service and sr.remind
    where s.reminders_on and shop_active(s.id)
      and c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      and d.due_date between current_date - 30 and current_date + 7
      and d.emailed_at is null
    order by d.due_date
    limit p_limit
  loop
    e := bb_service_email(r.s, r.c, r.service, r.due_date, r.message);
    select email into owner_email from members where shop_id = (r.s).id and role = 'owner' order by created_at limit 1;
    rid := bb_send(r.s, (r.c).email, (r.c).name, e->>'subject', e->>'html', owner_email);
    exit when rid is null;
    update customer_due set emailed_at = now() where customer_id = (r.c).id and service = r.service;
    insert into email_log (shop_id, customer_id, to_email, kind, request_id) values ((r.s).id, (r.c).id, (r.c).email, 'reminder:' || r.service, rid);
    n := n + 1;
  end loop;
  return n;
end $$;
create or replace function public.bb_offer_email(s public.shops, c public.customers, k public.campaigns) returns json
language plpgsql stable security definer set search_path = public as $$
declare kt text := bb_pick(c.lang, k.title, k.title_es); kb text := bb_pick(c.lang, k.body, k.body_es); site text := bb_setting('site_url'); card text; unsub text; col text := coalesce(nullif(s.card_color,''), '#d7262b');
  first text := split_part(trim(c.name), ' ', 1); logo text := ''; book boolean := s.booking_url ~ '^https://'; body text;
begin
  card := site || 'card.html?t=' || c.card_token || case when c.lang = 'es' then '&lang=es' else '' end; unsub := card || '&unsub=1';
  if s.logo_url ~ '^https://' then
    logo := '<img src="' || bb_html(s.logo_url) || '" alt="" width="44" height="44" style="width:44px;height:44px;border-radius:10px;background:#fff;object-fit:contain;vertical-align:middle;margin-right:12px">';
  end if;
  body := '<div style="background:#f2f3f5;padding:24px 12px;font-family:Arial,Helvetica,sans-serif;color:#16181d">'
    || '<div style="max-width:480px;margin:0 auto;background:#ffffff;border-radius:16px;overflow:hidden">'
    || '<div style="background:' || col || ';color:#ffffff;padding:20px 24px;font-size:20px;font-weight:800">' || logo || bb_html(s.name) || '</div>'
    || '<div style="padding:24px 24px 8px"><div style="font-size:14px;color:#5a6372;margin-bottom:6px">' || bb_t(c.lang, 'Hi ' || bb_html(first) || ', a special for you', 'Hola ' || bb_html(first) || ', una oferta especial para usted') || '</div>'
    || '<h1 style="font-size:24px;margin:0 0 12px">' || bb_html(kt) || '</h1>'
    || case when trim(kb) <> '' then '<p style="font-size:16px;line-height:1.5;margin:0 0 18px">' || replace(bb_html(kb), E'\n', '<br>') || '</p>' else '' end
    || '<div style="margin:0 0 20px;padding:16px;border:2px dashed ' || col || ';border-radius:12px;text-align:center">'
    || case when k.code <> '' then '<div style="font-size:13px;color:#5a6372">' || bb_t(c.lang, 'Coupon code', 'Código del cupón') || '</div><div style="font-size:26px;font-weight:800;letter-spacing:2px;margin:2px 0 6px">' || bb_html(k.code) || '</div>' else '' end
    || '<div style="font-size:14px">' || bb_t(c.lang, 'It''s saved on your rewards card. Show it at the counter.', 'Está guardado en su tarjeta de recompensas. Muéstrelo en el mostrador.') || '</div>'
    || case when k.expires_on is not null then '<div style="font-size:13px;color:#5a6372;margin-top:6px">' || bb_t(c.lang, 'Good through ' || to_char(k.expires_on, 'FMMonth FMDD, YYYY'), 'Válido hasta el ' || bb_fecha(k.expires_on) || ' de ' || extract(year from k.expires_on)) || '</div>' else '' end
    || '</div>'
    || case when book then '<a href="' || bb_html(s.booking_url) || '" style="display:inline-block;background:' || col || ';color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 8px 10px 0">' || bb_t(c.lang, 'Book online', 'Reservar en línea') || '</a>' else '' end
    || case when s.phone <> '' then '<a href="tel:' || regexp_replace(s.phone, '[^0-9+]', '', 'g') || '" style="display:inline-block;background:'
         || case when book then '#ffffff;color:#16181d;border:2px solid #16181d' else col || ';color:#ffffff' end
         || ';text-decoration:none;font-weight:700;font-size:16px;padding:12px 22px;border-radius:12px;margin:0 8px 10px 0">' || case when book then bb_t(c.lang, 'Call: ', 'Llamar: ') else bb_t(c.lang, 'Call to book: ', 'Llamar para reservar: ') end || bb_html(s.phone) || '</a>' else '' end
    || '<a href="' || card || '" style="display:inline-block;background:#16181d;color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 0 10px">' || bb_t(c.lang, 'See my card', 'Ver mi tarjeta') || '</a>'
    || '</div><div style="padding:16px 24px 22px;font-size:12px;line-height:1.5;color:#5a6372">'
    || bb_html(s.name) || case when s.address <> '' then ' · ' || bb_html(s.address) else '' end
    || '<br>' || bb_t(c.lang, 'You get this because you are a rewards member. ', 'Recibe este correo porque es miembro de recompensas. ') || '<a href="' || unsub || '" style="color:#5a6372">' || bb_t(c.lang, 'Stop these emails', 'Dejar de recibir estos correos') || '</a>.'
    || '<br>' || bb_t(c.lang, 'Sent with BayBack', 'Enviado con BayBack') || '</div></div></div>';
  return json_build_object('subject', kt || ' · ' || s.name, 'html', body);
end $$;
create or replace function public.bb_reward_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare s shops; n int := 0; t reward_tiers;
begin
  if not exists (select 1 from push_subs where customer_id = new.id) then return new; end if;
  select * into s from shops where id = new.shop_id;
  if s.stamp_on and new.stamps >= s.stamp_goal and old.stamps < s.stamp_goal then
    n := n + bb_queue_push(new.id, s.name, bb_t(new.lang, 'Your next oil change is on us: ' || s.stamp_reward || '. Mention it at the counter!', '¡Su próximo cambio de aceite va por nuestra cuenta: ' || bb_pick('es', s.stamp_reward, s.stamp_reward_es) || '! Menciónelo en el mostrador.'), 'reward-stamps');
  end if;
  if new.points > old.points then
    select * into t from reward_tiers where shop_id = new.shop_id and points <= new.points and points > old.points order by points desc limit 1;
    if t.id is not null then
      n := n + bb_queue_push(new.id, s.name, bb_t(new.lang, 'You earned ' || t.title || '! Mention it on your next visit.', '¡Ganó ' || bb_pick('es', t.title, t.title_es) || '! Menciónelo en su próxima visita.'), 'reward-points');
    end if;
  end if;
  if n > 0 then perform bb_kick_push(); end if;
  return new;
end $$;
create or replace function public.run_auto_offers() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; s shops; k campaigns;
begin
  for r in
    select distinct on (c.id) c.id as cid, c.shop_id, a.id as kid
    from customers c
    join campaigns a on a.shop_id = c.shop_id and a.auto_on and a.auto_kind like 'away%'
    join bb_auto_defaults() d on d.kind = a.auto_kind
    where shop_active(c.shop_id)
      and coalesce(c.last_visit_at, c.joined_at) <= now() - make_interval(days => d.days)
    order by c.id, d.days desc
  loop
    if exists (select 1 from customer_offers o where o.campaign_id = r.kid and o.customer_id = r.cid
               and o.created_at >= (select coalesce(last_visit_at, joined_at) from customers where id = r.cid)) then continue; end if;
    select * into k from campaigns where id = r.kid;
    insert into customer_offers (campaign_id, customer_id, shop_id, expires_on) values (k.id, r.cid, r.shop_id, current_date + k.valid_days);
    if k.by_push and exists (select 1 from push_subs p where p.customer_id = r.cid) then
      select * into s from shops where id = r.shop_id;
      perform bb_queue_push(r.cid, s.name, bb_pick((select lang from customers where id = r.cid), k.title, k.title_es) || case when k.code <> '' then bb_t((select lang from customers where id = r.cid), ' · Code ', ' · Código ') || k.code else '' end || bb_t((select lang from customers where id = r.cid), '. Tap to see it on your card.', '. Toque para verlo en su tarjeta.'), 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.cid and pushed_at is null;
    end if;
    n := n + 1;
  end loop;
  for r in
    select c.id as cid, c.shop_id, a.id as kid
    from customers c join campaigns a on a.shop_id = c.shop_id and a.auto_on and a.auto_kind = 'birthday'
    where shop_active(c.shop_id) and c.birthday is not null
      and exists (select 1 from generate_series(0, 3) g
                  where to_char(current_date - g, 'MM-DD') = to_char(c.birthday, 'MM-DD')
                     or (to_char(c.birthday, 'MM-DD') = '02-29' and to_char(current_date - g, 'MM-DD') = '02-28'
                         and extract(day from (date_trunc('year', current_date) + interval '2 months' - interval '1 day')) = 28))
      and not exists (select 1 from customer_offers o where o.campaign_id = a.id and o.customer_id = c.id and o.created_at > now() - interval '300 days')
  loop
    select * into k from campaigns where id = r.kid;
    insert into customer_offers (campaign_id, customer_id, shop_id, expires_on) values (k.id, r.cid, r.shop_id, current_date + k.valid_days);
    if k.by_push and exists (select 1 from push_subs p where p.customer_id = r.cid) then
      select * into s from shops where id = r.shop_id;
      perform bb_queue_push(r.cid, s.name, bb_pick((select lang from customers where id = r.cid), k.title, k.title_es) || case when k.code <> '' then bb_t((select lang from customers where id = r.cid), ' · Code ', ' · Código ') || k.code else '' end || bb_t((select lang from customers where id = r.cid), '. Tap to see it on your card.', '. Toque para verlo en su tarjeta.'), 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.cid and pushed_at is null;
    end if;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
  return n;
end $$;
drop function if exists public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean);
create or replace function public.create_campaign(p_shop uuid, p_title text, p_body text, p_code text, p_expires date,
  p_audience text, p_days int, p_email boolean, p_push boolean, p_title_es text default '', p_body_es text default '') returns json
language plpgsql security definer set search_path = public as $$
declare k campaigns; s shops; n int; pushes int := 0; mails int := 0; r record;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  perform require_staff(p_shop);
  if p_expires is not null and p_expires < current_date then raise exception 'expired_date'; end if;
  if (select count(*) from campaigns where shop_id = p_shop and auto_kind is null and created_at > now() - interval '1 day') >= 5 then raise exception 'too_many_campaigns'; end if;
  select * into s from shops where id = p_shop;
  insert into campaigns (shop_id, title, title_es, body, body_es, code, expires_on, audience, away_days, by_email, by_push, created_by)
  values (p_shop, trim(p_title), trim(coalesce(p_title_es,'')), trim(coalesce(p_body,'')), trim(coalesce(p_body_es,'')), upper(trim(coalesce(p_code,''))), p_expires, p_audience,
          case when p_audience = 'away' then greatest(coalesce(p_days, 90), 1) end, coalesce(p_email, true), coalesce(p_push, true), auth.uid())
  returning * into k;
  insert into customer_offers (campaign_id, customer_id, shop_id)
  select k.id, a, p_shop from bb_audience(p_shop, p_audience, p_days) a;
  get diagnostics n = row_count;
  if k.by_push then
    for r in select o.customer_id from customer_offers o where o.campaign_id = k.id
             and exists (select 1 from push_subs p where p.customer_id = o.customer_id) loop
      perform bb_queue_push(r.customer_id, s.name, bb_pick((select lang from customers where id = r.customer_id), k.title, k.title_es) || case when k.code <> '' then bb_t((select lang from customers where id = r.customer_id), ' · Code ', ' · Código ') || k.code else '' end || bb_t((select lang from customers where id = r.customer_id), '. Tap to see it on your card.', '. Toque para verlo en su tarjeta.'), 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.customer_id;
      pushes := pushes + 1;
    end loop;
    if pushes > 0 then perform bb_kick_push(); end if;
  end if;
  if k.by_email then mails := send_campaign_emails(250); end if;
  return json_build_object('id', k.id, 'recipients', n, 'pushed', pushes, 'emailed_now', mails);
end $$;
create or replace function public.bb_auto_defaults_es() returns table (kind text, title text, body text)
language sql immutable as $$
  values ('away100', '¡Lo extrañamos! $15 de descuento en su próximo servicio', 'Hace tiempo que no vemos su carro. Regrese y le descontamos $15 en cualquier servicio.'),
         ('away180', 'Ya pasaron 6 meses: 15% de descuento en cualquier servicio', 'Es probable que a su carro le toque una revisión. Tráigalo y ahorre 15%.'),
         ('away365', 'Bienvenido de nuevo: $25 de descuento en cualquier servicio', 'Ya pasó un año. Nos encantaría volver a verlo. $25 de descuento en cualquier servicio.'),
         ('birthday', '¡Feliz cumpleaños! $20 de descuento en cualquier servicio', 'Nuestro regalo para usted. Úselo cuando quiera este mes.')
$$;
-- Shops that already saved their automatic offers get the Spanish starting text too.
update public.campaigns k set title_es = e.title, body_es = e.body
from public.bb_auto_defaults_es() e, public.bb_auto_defaults() d
where k.auto_kind = e.kind and d.kind = e.kind and k.title_es = '' and k.title = d.title and k.body = d.body;
create or replace function public.auto_offers(p_shop uuid) returns json
language sql stable security definer set search_path = public as $$
  select case when not is_shop_owner(p_shop) then '[]'::json else coalesce(json_agg(json_build_object(
    'kind', d.kind, 'days', d.days, 'on', coalesce(k.auto_on, false),
    'title', coalesce(k.title, d.title), 'body', coalesce(k.body, d.body),
    'title_es', coalesce(nullif(k.title_es, ''), case when k.id is null or k.title = d.title then e.title end, ''),
    'body_es', coalesce(nullif(k.body_es, ''), case when k.id is null or k.body = d.body then e.body end, ''), 'code', coalesce(k.code, d.code),
    'valid_days', coalesce(k.valid_days, d.valid_days), 'by_email', coalesce(k.by_email, true), 'by_push', coalesce(k.by_push, true),
    'sent', (select count(*) from customer_offers o where o.campaign_id = k.id),
    'used', (select count(*) from customer_offers o where o.campaign_id = k.id and o.used_at is not null))
    order by coalesce(d.days, 9999)), '[]'::json) end
  from bb_auto_defaults() d left join bb_auto_defaults_es() e on e.kind = d.kind left join campaigns k on k.shop_id = p_shop and k.auto_kind = d.kind
$$;
drop function if exists public.save_auto_offer(uuid,text,boolean,text,text,text,int,boolean,boolean);
create or replace function public.save_auto_offer(p_shop uuid, p_kind text, p_on boolean, p_title text, p_body text, p_code text,
  p_valid_days int, p_email boolean, p_push boolean, p_title_es text default '', p_body_es text default '') returns json
language plpgsql security definer set search_path = public as $$
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  if p_kind not in (select kind from bb_auto_defaults()) then raise exception 'bad_auto_kind'; end if;
  insert into campaigns (shop_id, title, title_es, body, body_es, code, audience, by_email, by_push, created_by, auto_kind, auto_on, valid_days)
  values (p_shop, trim(p_title), trim(coalesce(p_title_es,'')), trim(coalesce(p_body,'')), trim(coalesce(p_body_es,'')), upper(trim(coalesce(p_code,''))), 'auto', coalesce(p_email,true), coalesce(p_push,true), auth.uid(), p_kind, coalesce(p_on,false), coalesce(p_valid_days,30))
  on conflict (shop_id, auto_kind) where auto_kind is not null do update set
    title = excluded.title, title_es = excluded.title_es, body = excluded.body, body_es = excluded.body_es, code = excluded.code, by_email = excluded.by_email, by_push = excluded.by_push,
    auto_on = excluded.auto_on, valid_days = excluded.valid_days;
  return auto_offers(p_shop);
end $$;
create or replace function public.bb_sync_first_tier() returns trigger
language plpgsql security definer set search_path = public as $$
declare sid uuid := coalesce(new.shop_id, old.shop_id); t reward_tiers;
begin
  select * into t from reward_tiers where shop_id = sid order by points, id limit 1;
  if t.id is not null then update shops set reward_goal = t.points, reward_text = t.title, reward_text_es = t.title_es where id = sid;
  elsif exists (select 1 from shops where id = sid) then  -- never leave a shop with no reward
    insert into reward_tiers (shop_id, points, title, title_es) select id, reward_goal, reward_text, reward_text_es from shops where id = sid;
  end if;
  return null;
end $$;
create or replace function public.campaign_text_list(p_campaign bigint) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', c.id, 'name', c.name, 'phone', c.phone, 'card_token', c.card_token, 'lang', c.lang) order by c.name), '[]'::json)
  from customer_offers o join customers c on c.id = o.customer_id join campaigns k on k.id = o.campaign_id
  where o.campaign_id = p_campaign and is_shop_owner(k.shop_id)
    and o.used_at is null and o.emailed_at is null and o.pushed_at is null and c.phone <> '' and c.texts_ok
$$;
-- Staff can set a customer's language at the counter.
grant update (lang) on public.customers to authenticated;

revoke execute on function public.bb_auto_defaults_es(), public.bb_tiers(uuid), public.bb_card_offers(uuid), public.send_due_reminders(int), public.run_auto_offers(),
  public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean,text,text), public.save_auto_offer(uuid,text,boolean,text,text,text,int,boolean,boolean,text,text),
  public.bb_offer_email(public.shops, public.customers, public.campaigns) from public, anon, authenticated;
grant execute on function public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean,text,text),
  public.save_auto_offer(uuid,text,boolean,text,text,text,int,boolean,boolean,text,text) to authenticated;
grant execute on function public.get_shop(text), public.get_card(uuid) to anon, authenticated;
