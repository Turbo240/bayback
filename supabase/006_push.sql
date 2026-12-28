-- BayBack update 006: phone notifications (Web Push) for oil-change reminders and unlocked rewards.
-- Safe to run more than once. Sending is done by the "bayback-push" Supabase function.

create table if not exists public.push_subs (
  id          bigint generated always as identity primary key,
  customer_id uuid not null references public.customers on delete cascade,
  endpoint    text not null unique,
  p256dh      text not null,
  auth        text not null,
  created_at  timestamptz not null default now()
);
create index if not exists push_subs_customer on public.push_subs (customer_id);

create table if not exists public.push_outbox (
  id         bigint generated always as identity primary key,
  sub_id     bigint not null references public.push_subs on delete cascade,
  payload    jsonb not null,
  status     text not null default 'queued' check (status in ('queued','sending','sent','failed')),
  http_status int,
  error      text,
  created_at timestamptz not null default now(),
  sent_at    timestamptz
);
create index if not exists push_outbox_queued on public.push_outbox (id) where status = 'queued';

alter table public.push_subs   enable row level security;
alter table public.push_outbox enable row level security;
revoke all on public.push_subs, public.push_outbox from anon, authenticated;

alter table public.customers add column if not exists last_push_at timestamptz;

insert into public.bb_settings values
  ('push_fn_url', 'https://kgtlxnroebpksufgeqpd.supabase.co/functions/v1/bayback-push')
on conflict (key) do nothing;

-- ---------- Customer side (from their card) ----------
create or replace function public.get_push_key() returns text
language sql stable security definer set search_path = public as $$ select value from bb_settings where key = 'vapid_public' $$;

create or replace function public.save_push_sub(p_token uuid, p_endpoint text, p_p256dh text, p_auth text) returns boolean
language plpgsql security definer set search_path = public as $$
declare cid uuid;
begin
  select id into cid from customers where card_token = p_token;
  if cid is null then raise exception 'card_not_found'; end if;
  -- Only real browser push services (keeps our sender from calling anywhere else).
  if p_endpoint !~ '^https://([a-z0-9-]+\.)*(fcm\.googleapis\.com|android\.googleapis\.com|push\.services\.mozilla\.com|push\.apple\.com|notify\.windows\.com)(:443)?/'
     or length(p_endpoint) > 1000 then raise exception 'bad_push_endpoint'; end if;
  if coalesce(p_p256dh,'') !~ '^[A-Za-z0-9_-]{80,100}$' or coalesce(p_auth,'') !~ '^[A-Za-z0-9_-]{16,32}$' then raise exception 'bad_push_keys'; end if;
  insert into push_subs (customer_id, endpoint, p256dh, auth) values (cid, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set customer_id = excluded.customer_id, p256dh = excluded.p256dh, auth = excluded.auth;
  -- At most 5 phones per card.
  delete from push_subs where customer_id = cid and id not in (select id from push_subs where customer_id = cid order by created_at desc limit 5);
  return true;
end $$;

create or replace function public.remove_push_sub(p_token uuid, p_endpoint text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  delete from push_subs where endpoint = p_endpoint and customer_id = (select id from customers where card_token = p_token);
  return found;
end $$;

-- ---------- Queue + wake the sender ----------
create or replace function public.bb_kick_push() returns void
language plpgsql security definer set search_path = public as $$
declare u text := bb_setting('push_fn_url');
begin
  if u is null or to_regnamespace('net') is null then return; end if;
  execute 'select net.http_post(url := $1, body := ''{}''::jsonb, headers := ''{"Content-Type":"application/json"}''::jsonb, timeout_milliseconds := 30000)' using u;
end $$;

create or replace function public.bb_queue_push(p_customer uuid, p_title text, p_body text, p_tag text) returns int
language plpgsql security definer set search_path = public as $$
declare n int; tok uuid;
begin
  select card_token into tok from customers where id = p_customer;
  insert into push_outbox (sub_id, payload)
  select id, jsonb_build_object('title', left(p_title, 60), 'body', left(p_body, 180), 'tag', p_tag,
                                'url', 'card.html?t=' || tok)
  from push_subs where customer_id = p_customer;
  get diagnostics n = row_count;
  return n;
end $$;

-- Reward unlocked: tell the customer right away.
create or replace function public.bb_reward_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare s shops; n int := 0;
begin
  if not exists (select 1 from push_subs where customer_id = new.id) then return new; end if;
  select * into s from shops where id = new.shop_id;
  if s.stamp_on and new.stamps >= s.stamp_goal and old.stamps < s.stamp_goal then
    n := n + bb_queue_push(new.id, s.name, 'Your next oil change is on us: ' || s.stamp_reward || '. Mention it at the counter!', 'reward-stamps');
  end if;
  if new.points >= s.reward_goal and old.points < s.reward_goal then
    n := n + bb_queue_push(new.id, s.name, 'You earned ' || s.reward_text || '! Mention it on your next visit.', 'reward-points');
  end if;
  if n > 0 then perform bb_kick_push(); end if;
  return new;
end $$;
drop trigger if exists customers_reward_push on public.customers;
create trigger customers_reward_push after update of stamps, points on public.customers
  for each row execute function public.bb_reward_push();

-- Daily: oil change due within 7 days (or up to 30 days overdue), one notification per due date.
create or replace function public.send_push_reminders(p_limit int default 500) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; due text;
begin
  for r in
    select c.id, c.name, c.vehicle, c.next_service_date, s.name as shop
    from customers c join shops s on s.id = c.shop_id
    where s.reminders_on and shop_active(s.id)
      and exists (select 1 from push_subs p where p.customer_id = c.id)
      and c.next_service_note ilike '%oil%'
      and c.next_service_date between current_date - 30 and current_date + 7
      and (c.last_push_at is null or c.last_push_at < c.last_visit_at)
    order by c.next_service_date limit p_limit
  loop
    due := case when r.next_service_date < current_date then 'overdue'
                when r.next_service_date = current_date then 'due today'
                else 'due ' || to_char(r.next_service_date, 'FMMon FMDD') end;
    perform bb_queue_push(r.id, r.shop, 'Hi ' || split_part(trim(r.name), ' ', 1) || ', your oil change is ' || due
      || case when r.vehicle <> '' then ' for your ' || r.vehicle else '' end || '. Tap to book.', 'oil-due');
    update customers set last_push_at = now() where id = r.id;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
  return n;
end $$;

-- ---------- Used only by the sender function (service role) ----------
create or replace function public.bb_get_vapid() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('public', (select value from bb_settings where key = 'vapid_public'),
                           'private_jwk', (select value::json from bb_settings where key = 'vapid_private'))
$$;
drop function if exists public.bb_set_vapid(text, jsonb);
create or replace function public.bb_set_vapid(p_public text, p_private jsonb) returns boolean
language sql security definer set search_path = public as $$
  insert into bb_settings values ('vapid_public', p_public), ('vapid_private', p_private::text) on conflict (key) do nothing;
  select true
$$;
create or replace function public.push_claim(p_limit int default 50) returns json
language sql security definer set search_path = public as $$
  with c as (
    update push_outbox o set status = 'sending'
    where o.id in (select id from push_outbox where status = 'queued' order by id limit p_limit for update skip locked)
    returning o.id, o.sub_id, o.payload)
  select coalesce(json_agg(json_build_object('id', c.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'payload', c.payload)), '[]'::json)
  from c join push_subs s on s.id = c.sub_id
$$;
drop function if exists public.push_done(jsonb);
create or replace function public.push_done(p_results jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  for r in select * from jsonb_array_elements(p_results) loop
    update push_outbox set status = case when (r->>'ok')::boolean then 'sent' else 'failed' end,
           http_status = nullif(r->>'status','')::int, error = left(r->>'error', 200), sent_at = now()
    where id = (r->>'id')::bigint;
    -- The phone turned notifications off or the subscription expired: forget it.
    if (r->>'status') in ('404','410') then
      delete from push_subs where id = (select sub_id from push_outbox where id = (r->>'id')::bigint);
    end if;
  end loop;
  return true;
end $$;

-- Daily job now sends emails and notifications.
do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'bayback-reminders';
    perform cron.schedule('bayback-reminders', '0 14 * * *', 'select public.send_due_reminders(); select public.send_push_reminders();');
  end if;
end $$;

revoke execute on function public.get_push_key(), public.save_push_sub(uuid,text,text,text), public.remove_push_sub(uuid,text),
  public.bb_kick_push(), public.bb_queue_push(uuid,text,text,text), public.bb_reward_push(), public.send_push_reminders(int),
  public.bb_get_vapid(), public.bb_set_vapid(text,jsonb), public.push_claim(int), public.push_done(jsonb) from public, anon, authenticated;
grant execute on function public.get_push_key(), public.save_push_sub(uuid,text,text,text), public.remove_push_sub(uuid,text) to anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.bb_get_vapid(), public.bb_set_vapid(text,jsonb), public.push_claim(int), public.push_done(jsonb) to service_role;
  end if;
end $$;
