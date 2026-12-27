-- BayBack update 004: service types at check-in, oil-change stamp card, automatic reminder emails.
-- Safe to run more than once.

-- ---------- Settings per shop ----------
alter table public.shops add column if not exists stamp_on       boolean not null default true;
alter table public.shops add column if not exists stamp_goal     int     not null default 5;
alter table public.shops add column if not exists stamp_reward   text    not null default 'Free oil change';
alter table public.shops add column if not exists oil_months     int     not null default 3;
alter table public.shops add column if not exists reminders_on   boolean not null default false;
alter table public.shops add column if not exists reminder_offer text    not null default '';
do $$ begin
  alter table public.shops add constraint shops_stamp_goal_check check (stamp_goal between 2 and 20);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.shops add constraint shops_oil_months_check check (oil_months between 1 and 24);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.shops add constraint shops_stamp_reward_check check (length(stamp_reward) between 1 and 80);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.shops add constraint shops_reminder_offer_check check (length(reminder_offer) <= 120);
exception when duplicate_object then null; end $$;
grant update (stamp_on, stamp_goal, stamp_reward, oil_months, reminders_on, reminder_offer) on public.shops to authenticated;

-- ---------- Per customer ----------
alter table public.customers add column if not exists stamps           int not null default 0;
alter table public.customers add column if not exists emails_ok        boolean not null default true;
alter table public.customers add column if not exists last_reminder_at timestamptz;
grant update (emails_ok) on public.customers to authenticated;

-- ---------- Per visit ----------
alter table public.activity add column if not exists service text not null default '';
alter table public.activity add column if not exists stamps  int  not null default 0;

-- The services a shop can pick at the counter.
create or replace function public.bb_services() returns text[]
language sql immutable as $$
  select array['Oil change','Brakes','Tires','Inspection','Alignment','Battery','Diagnostics','A/C','Engine','Transmission','Other']
$$;

-- ---------- Log a visit: oil change = one stamp; anything else = points ----------
create or replace function public.add_service(p_customer uuid, p_service text, p_amount numeric default null,
  p_note text default '', p_mileage int default null)
returns public.customers
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; sid uuid; pts int := 0; st int := 0; svc text := trim(coalesce(p_service,'')); nt text;
begin
  select shop_id into sid from customers where id = p_customer;
  if sid is null then raise exception 'no_such_customer'; end if;
  perform require_staff(sid);
  if not (svc = any(bb_services())) then raise exception 'bad_service'; end if;
  if p_amount is not null and (p_amount < 0 or p_amount > 100000) then raise exception 'bad_amount'; end if;
  select * into s from shops where id = sid;
  nt := coalesce(nullif(trim(p_note),''), svc);
  if svc = 'Oil change' and s.stamp_on then
    st := 1;
  else
    if p_amount is null or p_amount <= 0 then raise exception 'bad_amount'; end if;
    pts := floor(p_amount * s.points_per_dollar);
  end if;
  update customers set points = points + pts, stamps = stamps + st, visits = visits + 1,
         spent = spent + coalesce(p_amount, 0), last_visit_at = now(), mileage = coalesce(p_mileage, mileage),
         next_service_date = case when svc = 'Oil change' then (current_date + make_interval(months => s.oil_months))::date else next_service_date end,
         next_service_note = case when svc = 'Oil change' then 'Oil change' else next_service_note end,
         last_reminder_at  = case when svc = 'Oil change' then null else last_reminder_at end
  where id = p_customer returning * into c;
  insert into activity (shop_id, customer_id, kind, points, amount, note, service, stamps, staff_id)
  values (sid, c.id, 'earn', pts, p_amount, nt, svc, st, auth.uid());
  return c;
end $$;

-- ---------- Use a full stamp card ----------
create or replace function public.redeem_stamps(p_customer uuid) returns public.customers
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; sid uuid;
begin
  select shop_id into sid from customers where id = p_customer;
  if sid is null then raise exception 'no_such_customer'; end if;
  perform require_staff(sid);
  select * into s from shops where id = sid;
  update customers set stamps = stamps - s.stamp_goal where id = p_customer and stamps >= s.stamp_goal returning * into c;
  if c.id is null then raise exception 'not_enough_stamps'; end if;
  insert into activity (shop_id, customer_id, kind, points, note, service, stamps, staff_id)
  values (sid, c.id, 'redeem', 0, 'Redeemed: ' || s.stamp_reward, 'Oil change', -s.stamp_goal, auth.uid());
  return c;
end $$;

-- ---------- Join page: email opt-in ----------
create or replace function public.join_rewards(
  p_slug text, p_name text, p_phone text, p_email text, p_vehicle text,
  p_birthday date, p_texts_ok boolean, p_emails_ok boolean
) returns json
language plpgsql security definer set search_path = public as $$
declare r json;
begin
  r := join_rewards(p_slug, p_name, p_phone, p_email, p_vehicle, p_birthday, p_texts_ok);
  update customers set emails_ok = coalesce(p_emails_ok, true) where card_token = (r->>'token')::uuid;
  return r;
end $$;

-- ---------- Public: shop page and card (now with stamps) ----------
create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'bonus', signup_bonus, 'phone', phone, 'address', address,
    'review_url', review_url, 'logo_url', logo_url, 'card_theme', card_theme, 'card_color', card_color,
    'stamp_on', stamp_on, 'stamp_goal', stamp_goal, 'stamp_reward', stamp_reward, 'reminders_on', reminders_on,
    'open', status <> 'canceled')
  from shops where slug = lower(p_slug)
$$;

create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'stamps', c.stamps, 'vehicle', c.vehicle,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'emails_ok', c.emails_ok, 'has_email', c.email <> '',
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text,
                              'rate', s.points_per_dollar, 'phone', s.phone, 'address', s.address, 'review_url', s.review_url,
                              'logo_url', s.logo_url, 'card_theme', s.card_theme, 'card_color', s.card_color,
                              'stamp_on', s.stamp_on, 'stamp_goal', s.stamp_goal, 'stamp_reward', s.stamp_reward),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, stamps, service, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;

-- Customer turns reminder emails on or off from their card (the email's unsubscribe link lands here).
create or replace function public.set_card_emails(p_token uuid, p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  update customers set emails_ok = coalesce(p_on, false) where card_token = p_token;
  return found;
end $$;

-- =====================================================================
-- Automatic reminder emails (sent once a day through Brevo)
-- Needs: the Brevo API key saved in Supabase Vault under the name  brevo_api_key
-- =====================================================================
create table if not exists public.bb_settings (key text primary key, value text not null);
alter table public.bb_settings enable row level security;
revoke all on public.bb_settings from anon, authenticated;
insert into public.bb_settings values
  ('site_url', 'https://turbo240.github.io/bayback/'),
  ('sender_email', 'ztzehaie.cartech@gmail.com'),
  ('sender_name_suffix', ' via BayBack')
on conflict (key) do nothing;

create table if not exists public.email_log (
  id          bigint generated always as identity primary key,
  shop_id     uuid references public.shops on delete cascade,
  customer_id uuid references public.customers on delete set null,
  to_email    text not null,
  kind        text not null,
  request_id  bigint,
  created_at  timestamptz not null default now()
);
create index if not exists email_log_shop on public.email_log (shop_id, created_at desc);
alter table public.email_log enable row level security;
revoke all on public.email_log from anon, authenticated;
grant select on public.email_log to authenticated;
drop policy if exists email_log_read on public.email_log;
create policy email_log_read on public.email_log for select using (is_member(shop_id));

create or replace function public.bb_setting(k text) returns text
language sql stable security definer set search_path = public as $$ select value from bb_settings where key = k $$;

create or replace function public.bb_html(t text) returns text
language sql immutable as $$
  select replace(replace(replace(replace(coalesce(t,''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;')
$$;

-- Builds one reminder email (subject + html) for a customer.
create or replace function public.bb_reminder_email(s public.shops, c public.customers, p_test boolean default false)
returns json
language plpgsql stable security definer set search_path = public as $$
declare site text := bb_setting('site_url'); card text; unsub text; col text := coalesce(nullif(s.card_color,''), '#d7262b');
  first text := split_part(trim(c.name), ' ', 1); due text; body text; subj text; logo text := ''; offer text := ''; stampline text := '';
begin
  card  := site || 'card.html?t=' || c.card_token;
  unsub := card || '&unsub=1';
  due := case when c.next_service_date is null then 'soon'
              when c.next_service_date < current_date then 'overdue'
              else 'due ' || to_char(c.next_service_date, 'FMMonth FMDD') end;
  subj := case when p_test then '[Test] ' else '' end || 'Your oil change is ' || due || ' · ' || s.name;
  if s.logo_url ~ '^https://' then
    logo := '<img src="' || bb_html(s.logo_url) || '" alt="" width="44" height="44" style="width:44px;height:44px;border-radius:10px;background:#fff;object-fit:contain;vertical-align:middle;margin-right:12px">';
  end if;
  if trim(s.reminder_offer) <> '' then
    offer := '<div style="margin:0 0 22px;padding:14px 16px;border:2px dashed ' || col || ';border-radius:12px;font-size:16px;font-weight:700">' || bb_html(s.reminder_offer) || '</div>';
  end if;
  if s.stamp_on then
    stampline := '<p style="font-size:14px;color:#5a6372;margin:0 0 18px">Oil change stamps: <b style="color:#16181d">' || least(c.stamps, s.stamp_goal) || ' of ' || s.stamp_goal ||
      '</b> toward ' || bb_html(s.stamp_reward) || '.</p>';
  end if;
  body := '<div style="background:#f2f3f5;padding:24px 12px;font-family:Arial,Helvetica,sans-serif;color:#16181d">'
    || '<div style="max-width:480px;margin:0 auto;background:#ffffff;border-radius:16px;overflow:hidden">'
    || '<div style="background:' || col || ';color:#ffffff;padding:20px 24px;font-size:20px;font-weight:800">' || logo || bb_html(s.name) || '</div>'
    || '<div style="padding:24px 24px 8px"><h1 style="font-size:22px;margin:0 0 10px">Hi ' || bb_html(first) || ', your oil change is ' || due || '</h1>'
    || '<p style="font-size:16px;line-height:1.5;margin:0 0 18px">Time to bring your ' || bb_html(coalesce(nullif(c.vehicle,''), 'vehicle')) || ' in. '
    || 'Regular oil changes keep your engine healthy and help avoid bigger repairs.</p>'
    || offer || stampline
    || case when s.phone <> '' then '<a href="tel:' || regexp_replace(s.phone, '[^0-9+]', '', 'g') || '" style="display:inline-block;background:' || col || ';color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 8px 10px 0">Call to book: ' || bb_html(s.phone) || '</a>' else '' end
    || '<a href="' || card || '" style="display:inline-block;background:#16181d;color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 0 10px">See my rewards card</a>'
    || '</div>'
    || '<div style="padding:16px 24px 22px;font-size:12px;line-height:1.5;color:#5a6372">'
    || bb_html(s.name) || case when s.address <> '' then ' · ' || bb_html(s.address) else '' end
    || '<br>You get this because you are a rewards member. <a href="' || unsub || '" style="color:#5a6372">Stop these emails</a>.'
    || '<br>Sent with BayBack</div></div></div>';
  return json_build_object('subject', subj, 'html', body);
end $$;

-- Sends one email through Brevo. Returns the pg_net request id, or null if not set up.
create or replace function public.bb_send(p_shop public.shops, p_to text, p_to_name text, p_subject text, p_html text, p_reply_to text)
returns bigint
language plpgsql security definer set search_path = public as $$
declare k text; rid bigint;
begin
  if to_regclass('vault.decrypted_secrets') is null or to_regnamespace('net') is null then return null; end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = ''brevo_api_key'' limit 1' into k;
  if k is null or k = '' then return null; end if;
  execute 'select net.http_post(url := $1, headers := $2, body := $3, timeout_milliseconds := 10000)' into rid using
    'https://api.brevo.com/v3/smtp/email',
    jsonb_build_object('api-key', k, 'content-type', 'application/json', 'accept', 'application/json'),
    jsonb_build_object(
      'sender', jsonb_build_object('email', bb_setting('sender_email'), 'name', left(p_shop.name, 60) || bb_setting('sender_name_suffix')),
      'to', jsonb_build_array(jsonb_build_object('email', p_to, 'name', left(coalesce(p_to_name,''), 80))),
      'subject', p_subject, 'htmlContent', p_html)
    || case when coalesce(p_reply_to,'') <> '' then jsonb_build_object('replyTo', jsonb_build_object('email', p_reply_to, 'name', p_shop.name)) else '{}'::jsonb end;
  return rid;
end $$;

-- Daily job: oil changes due within 7 days (or up to 30 days overdue), one email per due date.
create or replace function public.send_due_reminders(p_limit int default 250) returns int
language plpgsql security definer set search_path = public as $$
declare r record; e json; n int := 0; rid bigint; owner_email text;
begin
  for r in
    select c, s from customers c join shops s on s.id = c.shop_id
    where s.reminders_on and shop_active(s.id)
      and c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      and c.next_service_note ilike '%oil%'
      and c.next_service_date between current_date - 30 and current_date + 7
      and (c.last_reminder_at is null or c.last_reminder_at < c.last_visit_at)
    order by c.next_service_date
    limit p_limit
  loop
    e := bb_reminder_email(r.s, r.c);
    select email into owner_email from members where shop_id = (r.s).id and role = 'owner' order by created_at limit 1;
    rid := bb_send(r.s, (r.c).email, (r.c).name, e->>'subject', e->>'html', owner_email);
    exit when rid is null;
    update customers set last_reminder_at = now() where id = (r.c).id;
    insert into email_log (shop_id, customer_id, to_email, kind, request_id) values ((r.s).id, (r.c).id, (r.c).email, 'oil_reminder', rid);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Owner: send a sample reminder to their own email.
create or replace function public.send_test_reminder(p_shop uuid) returns text
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; e json; to_email text; rid bigint;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  if (select count(*) from email_log where shop_id = p_shop and kind = 'test' and created_at > now() - interval '1 hour') >= 5 then raise exception 'too_many_tests'; end if;
  select * into s from shops where id = p_shop;
  select email into to_email from auth.users where id = auth.uid();
  c.name := 'Sample Customer'; c.vehicle := '2018 Honda Civic'; c.card_token := gen_random_uuid();
  c.next_service_date := current_date + 5; c.stamps := least(3, s.stamp_goal - 1);
  e := bb_reminder_email(s, c, true);
  rid := bb_send(s, to_email, 'Shop owner', e->>'subject', e->>'html', to_email);
  if rid is null then raise exception 'email_not_set_up'; end if;
  insert into email_log (shop_id, to_email, kind, request_id) values (p_shop, to_email, 'test', rid);
  return to_email;
end $$;

-- Schedule the daily run at 14:00 UTC (9 AM Eastern) when pg_cron is available.
do $$ begin
  begin create extension if not exists pg_cron; exception when others then null; end;
  if to_regnamespace('cron') is not null then
    perform cron.unschedule(jobid) from cron.job where jobname = 'bayback-reminders';
    perform cron.schedule('bayback-reminders', '0 14 * * *', 'select public.send_due_reminders()');
  end if;
end $$;

-- ---------- Who can call what ----------
revoke execute on function public.bb_services(), public.add_service(uuid,text,numeric,text,int), public.redeem_stamps(uuid),
  public.join_rewards(text,text,text,text,text,date,boolean,boolean), public.set_card_emails(uuid,boolean),
  public.bb_setting(text), public.bb_html(text), public.bb_reminder_email(public.shops, public.customers, boolean),
  public.bb_send(public.shops,text,text,text,text,text), public.send_due_reminders(int), public.send_test_reminder(uuid),
  public.get_shop(text), public.get_card(uuid) from public, anon, authenticated;
grant execute on function public.get_shop(text), public.get_card(uuid), public.set_card_emails(uuid,boolean),
  public.join_rewards(text,text,text,text,text,date,boolean,boolean), public.bb_services() to anon, authenticated;
grant execute on function public.add_service(uuid,text,numeric,text,int), public.redeem_stamps(uuid), public.send_test_reminder(uuid) to authenticated;
