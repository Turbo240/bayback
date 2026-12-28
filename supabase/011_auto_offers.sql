-- BayBack update 011: automatic offers (customers away 100 / 180 / 365 days, and birthdays).
-- Safe to run more than once.
alter table public.campaigns add column if not exists auto_kind text check (auto_kind in ('away100','away180','away365','birthday'));
alter table public.campaigns add column if not exists auto_on boolean not null default false;
alter table public.campaigns add column if not exists valid_days int not null default 30 check (valid_days between 1 and 365);
alter table public.campaigns drop constraint if exists campaigns_audience_check;
alter table public.campaigns add constraint campaigns_audience_check check (audience in ('all','away','due','birthday','new','auto'));
create unique index if not exists campaigns_auto_one on public.campaigns (shop_id, auto_kind) where auto_kind is not null;

alter table public.customer_offers add column if not exists expires_on date;
alter table public.customer_offers add column if not exists created_at timestamptz not null default now();
-- Automatic offers can reach the same customer again (next birthday, next time they stay away).
alter table public.customer_offers drop constraint if exists customer_offers_campaign_id_customer_id_key;
create index if not exists customer_offers_camp_cust on public.customer_offers (campaign_id, customer_id, created_at);

-- Suggested wording, used until the owner saves their own.
create or replace function public.bb_auto_defaults() returns table (kind text, days int, title text, body text, code text, valid_days int)
language sql immutable as $$
  values ('away100', 100, 'We miss you! $15 off your next service', 'It''s been a while since we saw your car. Come back and we''ll take $15 off any service.', 'MISSYOU15', 30),
         ('away180', 180, 'It''s been 6 months: 15% off any service', 'Your car is probably due for a check. Bring it in and save 15%.', 'COMEBACK15', 30),
         ('away365', 365, 'Welcome back: $25 off any service', 'It''s been a year. We''d love to see you again. $25 off any service.', 'WELCOME25', 45),
         ('birthday', null, 'Happy birthday! $20 off any service', 'Our gift to you. Use it any time this month.', 'BDAY20', 30)
$$;

create or replace function public.auto_offers(p_shop uuid) returns json
language sql stable security definer set search_path = public as $$
  select case when not is_shop_owner(p_shop) then '[]'::json else coalesce(json_agg(json_build_object(
    'kind', d.kind, 'days', d.days, 'on', coalesce(k.auto_on, false),
    'title', coalesce(k.title, d.title), 'body', coalesce(k.body, d.body), 'code', coalesce(k.code, d.code),
    'valid_days', coalesce(k.valid_days, d.valid_days), 'by_email', coalesce(k.by_email, true), 'by_push', coalesce(k.by_push, true),
    'sent', (select count(*) from customer_offers o where o.campaign_id = k.id),
    'used', (select count(*) from customer_offers o where o.campaign_id = k.id and o.used_at is not null))
    order by coalesce(d.days, 9999)), '[]'::json) end
  from bb_auto_defaults() d left join campaigns k on k.shop_id = p_shop and k.auto_kind = d.kind
$$;

create or replace function public.save_auto_offer(p_shop uuid, p_kind text, p_on boolean, p_title text, p_body text, p_code text,
  p_valid_days int, p_email boolean, p_push boolean) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  if p_kind not in (select kind from bb_auto_defaults()) then raise exception 'bad_auto_kind'; end if;
  insert into campaigns (shop_id, title, body, code, audience, by_email, by_push, created_by, auto_kind, auto_on, valid_days)
  values (p_shop, trim(p_title), trim(coalesce(p_body,'')), upper(trim(coalesce(p_code,''))), 'auto', coalesce(p_email,true), coalesce(p_push,true), auth.uid(), p_kind, coalesce(p_on,false), coalesce(p_valid_days,30))
  on conflict (shop_id, auto_kind) where auto_kind is not null do update set
    title = excluded.title, body = excluded.body, code = excluded.code, by_email = excluded.by_email, by_push = excluded.by_push,
    auto_on = excluded.auto_on, valid_days = excluded.valid_days;
  return auto_offers(p_shop);
end $$;

-- Daily: hand out automatic coupons. Away offers: the longest enabled step a customer has passed,
-- once per absence (a new visit resets it). Birthday: on the birthday (catches up 3 days), once a year.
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
      perform bb_queue_push(r.cid, s.name, k.title || case when k.code <> '' then ' · Code ' || k.code else '' end || '. Tap to see it on your card.', 'offer-' || k.id);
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
      perform bb_queue_push(r.cid, s.name, k.title || case when k.code <> '' then ' · Code ' || k.code else '' end || '. Tap to see it on your card.', 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.cid and pushed_at is null;
    end if;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
  return n;
end $$;

create or replace function public.send_campaign_emails(p_limit int default 250) returns int
language plpgsql security definer set search_path = public as $$
declare r record; e json; kk campaigns; n int := 0; rid bigint; owner_email text; room int := least(p_limit, bb_email_room());
begin
  if room <= 0 then return 0; end if;
  for r in
    select o.id as oid, o.expires_on as oexp, c, s, k
    from customer_offers o
    join campaigns k on k.id = o.campaign_id and k.by_email
    join customers c on c.id = o.customer_id
    join shops s on s.id = o.shop_id
    where o.emailed_at is null and o.used_at is null
      and coalesce(o.expires_on, k.expires_on, current_date) >= current_date
      and c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      and shop_active(s.id)
    order by o.id limit room
  loop
    kk := r.k; kk.expires_on := coalesce(r.oexp, kk.expires_on);
    e := bb_offer_email(r.s, r.c, kk);
    select email into owner_email from members where shop_id = (r.s).id and role = 'owner' order by created_at limit 1;
    rid := bb_send(r.s, (r.c).email, (r.c).name, e->>'subject', e->>'html', owner_email);
    exit when rid is null;
    update customer_offers set emailed_at = now() where id = r.oid;
    insert into email_log (shop_id, customer_id, to_email, kind, request_id) values ((r.s).id, (r.c).id, (r.c).email, 'campaign', rid);
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.create_campaign(p_shop uuid, p_title text, p_body text, p_code text, p_expires date,
  p_audience text, p_days int, p_email boolean, p_push boolean) returns json
language plpgsql security definer set search_path = public as $$
declare k campaigns; s shops; n int; pushes int := 0; mails int := 0; r record;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  perform require_staff(p_shop);
  if p_expires is not null and p_expires < current_date then raise exception 'expired_date'; end if;
  if (select count(*) from campaigns where shop_id = p_shop and auto_kind is null and created_at > now() - interval '1 day') >= 5 then raise exception 'too_many_campaigns'; end if;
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

create or replace function public.campaign_stats(p_shop uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.created_at desc), '[]'::json) from (
    select k.id, k.title, k.code, k.expires_on, k.audience, k.away_days, k.created_at,
      count(o.id) as recipients, count(o.emailed_at) as emailed, count(o.pushed_at) as pushed, count(o.used_at) as used
    from campaigns k left join customer_offers o on o.campaign_id = k.id
    where k.shop_id = p_shop and k.auto_kind is null and is_member(p_shop)
    group by k.id order by k.created_at desc limit 30) x
$$;

create or replace function public.bb_card_offers(p_customer uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', o.id, 'title', k.title, 'body', k.body, 'code', k.code, 'expires_on', coalesce(o.expires_on, k.expires_on)) order by o.id desc), '[]'::json)
  from customer_offers o join campaigns k on k.id = o.campaign_id
  where o.customer_id = p_customer and o.used_at is null and coalesce(o.expires_on, k.expires_on, current_date) >= current_date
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
  if coalesce(o.expires_on, k.expires_on, current_date) < current_date then raise exception 'offer_expired'; end if;
  update customer_offers set used_at = now(), used_by = auth.uid() where id = p_offer;
  insert into activity (shop_id, customer_id, kind, points, note, staff_id) values (o.shop_id, o.customer_id, 'adjust', 0, 'Used coupon: ' || k.title, auth.uid());
  return customer_offers_list(o.customer_id);
end $$;

do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'bayback-reminders';
    perform cron.schedule('bayback-reminders', '0 14 * * *', 'select public.send_due_reminders(); select public.send_push_reminders(); select public.run_auto_offers(); select public.send_campaign_emails();');
  end if;
end $$;

revoke execute on function public.bb_auto_defaults(), public.auto_offers(uuid), public.save_auto_offer(uuid,text,boolean,text,text,text,int,boolean,boolean),
  public.run_auto_offers(), public.send_campaign_emails(int), public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean),
  public.campaign_stats(uuid), public.bb_card_offers(uuid), public.use_offer(bigint) from public, anon, authenticated;
grant execute on function public.auto_offers(uuid), public.save_auto_offer(uuid,text,boolean,text,text,text,int,boolean,boolean),
  public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean), public.campaign_stats(uuid), public.use_offer(bigint) to authenticated;
