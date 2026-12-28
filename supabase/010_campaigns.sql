-- BayBack update 010: campaigns (specials and coupons sent to groups of customers).
-- Safe to run more than once.
create table if not exists public.campaigns (
  id          bigint generated always as identity primary key,
  shop_id     uuid not null references public.shops on delete cascade,
  title       text not null check (length(trim(title)) between 1 and 80),
  body        text not null default '' check (length(body) <= 400),
  code        text not null default '' check (length(code) <= 30),
  expires_on  date,
  audience    text not null check (audience in ('all','away','due','birthday','new')),
  away_days   int,
  by_email    boolean not null default true,
  by_push     boolean not null default true,
  created_by  uuid references auth.users on delete set null,
  created_at  timestamptz not null default now()
);
create index if not exists campaigns_shop on public.campaigns (shop_id, created_at desc);

create table if not exists public.customer_offers (
  id          bigint generated always as identity primary key,
  campaign_id bigint not null references public.campaigns on delete cascade,
  customer_id uuid not null references public.customers on delete cascade,
  shop_id     uuid not null references public.shops on delete cascade,
  emailed_at  timestamptz,
  pushed_at   timestamptz,
  used_at     timestamptz,
  used_by     uuid references auth.users on delete set null,
  unique (campaign_id, customer_id)
);
create index if not exists customer_offers_customer on public.customer_offers (customer_id);
create index if not exists customer_offers_unsent on public.customer_offers (id) where emailed_at is null;

alter table public.campaigns enable row level security;
alter table public.customer_offers enable row level security;
revoke all on public.campaigns, public.customer_offers from anon, authenticated;
grant select on public.campaigns to authenticated;
drop policy if exists campaigns_read on public.campaigns;
create policy campaigns_read on public.campaigns for select using (is_member(shop_id));

insert into public.bb_settings values ('daily_email_cap', '250') on conflict (key) do nothing;

-- ---------- Who is in a group ----------
create or replace function public.bb_audience(p_shop uuid, p_audience text, p_days int) returns setof uuid
language sql stable security definer set search_path = public as $$
  select c.id from customers c
  where c.shop_id = p_shop and case p_audience
    when 'all' then true
    when 'away' then c.last_visit_at < now() - make_interval(days => greatest(coalesce(p_days, 90), 1))
    when 'due' then exists (select 1 from customer_due d where d.customer_id = c.id and d.due_date <= current_date + 30)
                    or (c.next_service_date is not null and c.next_service_date <= current_date + 30)
    when 'birthday' then c.birthday is not null and extract(month from c.birthday) = extract(month from current_date)
    when 'new' then c.joined_at > now() - interval '30 days'
    else false end
$$;

create or replace function public.campaign_preview(p_shop uuid, p_audience text, p_days int default 90) returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  select json_build_object(
    'total', count(*),
    'email', count(*) filter (where c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    'push',  count(*) filter (where exists (select 1 from push_subs p where p.customer_id = c.id)),
    'text_only', count(*) filter (where c.phone <> '' and c.texts_ok
                   and not (c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')
                   and not exists (select 1 from push_subs p where p.customer_id = c.id)))
  into r from customers c where c.id in (select bb_audience(p_shop, p_audience, p_days));
  return r;
end $$;

-- ---------- The coupon email ----------
create or replace function public.bb_offer_email(s public.shops, c public.customers, k public.campaigns) returns json
language plpgsql stable security definer set search_path = public as $$
declare site text := bb_setting('site_url'); card text; unsub text; col text := coalesce(nullif(s.card_color,''), '#d7262b');
  first text := split_part(trim(c.name), ' ', 1); logo text := ''; book boolean := s.booking_url ~ '^https://'; body text;
begin
  card := site || 'card.html?t=' || c.card_token; unsub := card || '&unsub=1';
  if s.logo_url ~ '^https://' then
    logo := '<img src="' || bb_html(s.logo_url) || '" alt="" width="44" height="44" style="width:44px;height:44px;border-radius:10px;background:#fff;object-fit:contain;vertical-align:middle;margin-right:12px">';
  end if;
  body := '<div style="background:#f2f3f5;padding:24px 12px;font-family:Arial,Helvetica,sans-serif;color:#16181d">'
    || '<div style="max-width:480px;margin:0 auto;background:#ffffff;border-radius:16px;overflow:hidden">'
    || '<div style="background:' || col || ';color:#ffffff;padding:20px 24px;font-size:20px;font-weight:800">' || logo || bb_html(s.name) || '</div>'
    || '<div style="padding:24px 24px 8px"><div style="font-size:14px;color:#5a6372;margin-bottom:6px">Hi ' || bb_html(first) || ', a special for you</div>'
    || '<h1 style="font-size:24px;margin:0 0 12px">' || bb_html(k.title) || '</h1>'
    || case when trim(k.body) <> '' then '<p style="font-size:16px;line-height:1.5;margin:0 0 18px">' || replace(bb_html(k.body), E'\n', '<br>') || '</p>' else '' end
    || '<div style="margin:0 0 20px;padding:16px;border:2px dashed ' || col || ';border-radius:12px;text-align:center">'
    || case when k.code <> '' then '<div style="font-size:13px;color:#5a6372">Coupon code</div><div style="font-size:26px;font-weight:800;letter-spacing:2px;margin:2px 0 6px">' || bb_html(k.code) || '</div>' else '' end
    || '<div style="font-size:14px">It''s saved on your rewards card. Show it at the counter.</div>'
    || case when k.expires_on is not null then '<div style="font-size:13px;color:#5a6372;margin-top:6px">Good through ' || to_char(k.expires_on, 'FMMonth FMDD, YYYY') || '</div>' else '' end
    || '</div>'
    || case when book then '<a href="' || bb_html(s.booking_url) || '" style="display:inline-block;background:' || col || ';color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 8px 10px 0">Book online</a>' else '' end
    || case when s.phone <> '' then '<a href="tel:' || regexp_replace(s.phone, '[^0-9+]', '', 'g') || '" style="display:inline-block;background:'
         || case when book then '#ffffff;color:#16181d;border:2px solid #16181d' else col || ';color:#ffffff' end
         || ';text-decoration:none;font-weight:700;font-size:16px;padding:12px 22px;border-radius:12px;margin:0 8px 10px 0">' || case when book then 'Call: ' else 'Call to book: ' end || bb_html(s.phone) || '</a>' else '' end
    || '<a href="' || card || '" style="display:inline-block;background:#16181d;color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 0 10px">See my card</a>'
    || '</div><div style="padding:16px 24px 22px;font-size:12px;line-height:1.5;color:#5a6372">'
    || bb_html(s.name) || case when s.address <> '' then ' · ' || bb_html(s.address) else '' end
    || '<br>You get this because you are a rewards member. <a href="' || unsub || '" style="color:#5a6372">Stop these emails</a>.'
    || '<br>Sent with BayBack</div></div></div>';
  return json_build_object('subject', k.title || ' · ' || s.name, 'html', body);
end $$;

-- How many more emails BayBack may send today (shared by all shops; Brevo free plan = 300/day).
create or replace function public.bb_email_room() returns int
language sql stable security definer set search_path = public as $$
  select greatest(0, coalesce(bb_setting('daily_email_cap')::int, 250) - (select count(*) from email_log where created_at >= date_trunc('day', now()))::int)
$$;

-- Sends waiting coupon emails, within today's room. Runs right after a campaign is created and every morning.
create or replace function public.send_campaign_emails(p_limit int default 250) returns int
language plpgsql security definer set search_path = public as $$
declare r record; e json; n int := 0; rid bigint; owner_email text; room int := least(p_limit, bb_email_room());
begin
  if room <= 0 then return 0; end if;
  for r in
    select o.id as oid, c, s, k
    from customer_offers o
    join campaigns k on k.id = o.campaign_id and k.by_email
    join customers c on c.id = o.customer_id
    join shops s on s.id = o.shop_id
    where o.emailed_at is null and o.used_at is null
      and (k.expires_on is null or k.expires_on >= current_date)
      and c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      and shop_active(s.id)
    order by o.id limit room
  loop
    e := bb_offer_email(r.s, r.c, r.k);
    select email into owner_email from members where shop_id = (r.s).id and role = 'owner' order by created_at limit 1;
    rid := bb_send(r.s, (r.c).email, (r.c).name, e->>'subject', e->>'html', owner_email);
    exit when rid is null;
    update customer_offers set emailed_at = now() where id = r.oid;
    insert into email_log (shop_id, customer_id, to_email, kind, request_id) values ((r.s).id, (r.c).id, (r.c).email, 'campaign', rid);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------- Owner creates and sends a campaign ----------
create or replace function public.create_campaign(p_shop uuid, p_title text, p_body text, p_code text, p_expires date,
  p_audience text, p_days int, p_email boolean, p_push boolean) returns json
language plpgsql security definer set search_path = public as $$
declare k campaigns; s shops; n int; pushes int := 0; mails int := 0; r record;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  perform require_staff(p_shop);
  if p_expires is not null and p_expires < current_date then raise exception 'expired_date'; end if;
  if (select count(*) from campaigns where shop_id = p_shop and created_at > now() - interval '1 day') >= 5 then raise exception 'too_many_campaigns'; end if;
  select * into s from shops where id = p_shop;
  insert into campaigns (shop_id, title, body, code, expires_on, audience, away_days, by_email, by_push, created_by)
  values (p_shop, trim(p_title), trim(coalesce(p_body,'')), upper(trim(coalesce(p_code,''))), p_expires, p_audience,
          case when p_audience = 'away' then greatest(coalesce(p_days, 90), 1) end, coalesce(p_email, true), coalesce(p_push, true), auth.uid())
  returning * into k;
  insert into customer_offers (campaign_id, customer_id, shop_id)
  select k.id, a, p_shop from bb_audience(p_shop, p_audience, p_days) a;
  get diagnostics n = row_count;
  if k.by_push then
    for r in select o.customer_id from customer_offers o where o.campaign_id = k.id
             and exists (select 1 from push_subs p where p.customer_id = o.customer_id) loop
      perform bb_queue_push(r.customer_id, s.name, k.title || case when k.code <> '' then ' · Code ' || k.code else '' end || '. Tap to see it on your card.', 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.customer_id;
      pushes := pushes + 1;
    end loop;
    if pushes > 0 then perform bb_kick_push(); end if;
  end if;
  if k.by_email then mails := send_campaign_emails(250); end if;
  return json_build_object('id', k.id, 'recipients', n, 'pushed', pushes, 'emailed_now', mails);
end $$;

-- Campaign history with results.
create or replace function public.campaign_stats(p_shop uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.created_at desc), '[]'::json) from (
    select k.id, k.title, k.code, k.expires_on, k.audience, k.away_days, k.created_at,
      count(o.id) as recipients, count(o.emailed_at) as emailed, count(o.pushed_at) as pushed, count(o.used_at) as used
    from campaigns k left join customer_offers o on o.campaign_id = k.id
    where k.shop_id = p_shop and is_member(p_shop)
    group by k.id order by k.created_at desc limit 30) x
$$;

-- Customers in a campaign who can only be reached by text (for the one-tap text list).
create or replace function public.campaign_text_list(p_campaign bigint) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', c.id, 'name', c.name, 'phone', c.phone, 'card_token', c.card_token) order by c.name), '[]'::json)
  from customer_offers o join customers c on c.id = o.customer_id join campaigns k on k.id = o.campaign_id
  where o.campaign_id = p_campaign and is_shop_owner(k.shop_id)
    and o.used_at is null and o.emailed_at is null and o.pushed_at is null and c.phone <> '' and c.texts_ok
$$;

-- ---------- Coupons on the card and at the counter ----------
create or replace function public.bb_card_offers(p_customer uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', o.id, 'title', k.title, 'body', k.body, 'code', k.code, 'expires_on', k.expires_on) order by k.created_at desc), '[]'::json)
  from customer_offers o join campaigns k on k.id = o.campaign_id
  where o.customer_id = p_customer and o.used_at is null and (k.expires_on is null or k.expires_on >= current_date)
$$;

create or replace function public.customer_offers_list(p_customer uuid) returns json
language sql stable security definer set search_path = public as $$
  select case when is_member((select shop_id from customers where id = p_customer)) then bb_card_offers(p_customer) else '[]'::json end
$$;

create or replace function public.use_offer(p_offer bigint) returns json
language plpgsql security definer set search_path = public as $$
declare o customer_offers; k campaigns;
begin
  select * into o from customer_offers where id = p_offer;
  if o.id is null then raise exception 'no_such_offer'; end if;
  perform require_staff(o.shop_id);
  select * into k from campaigns where id = o.campaign_id;
  if o.used_at is not null then raise exception 'offer_used'; end if;
  if k.expires_on is not null and k.expires_on < current_date then raise exception 'offer_expired'; end if;
  update customer_offers set used_at = now(), used_by = auth.uid() where id = p_offer;
  insert into activity (shop_id, customer_id, kind, points, note, staff_id) values (o.shop_id, o.customer_id, 'adjust', 0, 'Used coupon: ' || k.title, auth.uid());
  return customer_offers_list(o.customer_id);
end $$;

create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'stamps', c.stamps, 'vehicle', c.vehicle,
    'phone', c.phone, 'email', c.email, 'texts_ok', c.texts_ok,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'emails_ok', c.emails_ok, 'has_email', c.email <> '',
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text,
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



-- Morning job: reminders first, then waiting coupon emails.
do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'bayback-reminders';
    perform cron.schedule('bayback-reminders', '0 14 * * *', 'select public.send_due_reminders(); select public.send_push_reminders(); select public.send_campaign_emails();');
  end if;
end $$;

revoke execute on function public.bb_audience(uuid,text,int), public.campaign_preview(uuid,text,int), public.bb_offer_email(public.shops, public.customers, public.campaigns),
  public.bb_email_room(), public.send_campaign_emails(int), public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean),
  public.campaign_stats(uuid), public.campaign_text_list(bigint), public.bb_card_offers(uuid), public.customer_offers_list(uuid), public.use_offer(bigint),
  public.get_card(uuid) from public, anon, authenticated;
grant execute on function public.get_card(uuid) to anon, authenticated;
grant execute on function public.campaign_preview(uuid,text,int), public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean),
  public.campaign_stats(uuid), public.campaign_text_list(bigint), public.customer_offers_list(uuid), public.use_offer(bigint) to authenticated;
