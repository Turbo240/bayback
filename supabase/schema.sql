-- =====================================================================
-- BayBack: rewards and service reminders for auto repair shops
-- Multi-shop database. Paste into Supabase > SQL Editor > New query > Run.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Shops (one row per paying shop) ----------
create table public.shops (
  id                uuid primary key default gen_random_uuid(),
  slug              text unique not null check (slug ~ '^[a-z0-9]([a-z0-9-]{1,38}[a-z0-9])$'),
  name              text not null check (length(trim(name)) between 1 and 80),
  code_prefix       text not null default 'BB' check (code_prefix ~ '^[A-Z]{2,3}$'),
  points_per_dollar numeric not null default 1   check (points_per_dollar > 0),
  reward_goal       int     not null default 500 check (reward_goal > 0),
  reward_text       text    not null default '$25 off your next service',
  signup_bonus      int     not null default 50  check (signup_bonus >= 0),
  phone             text    not null default '',
  address           text    not null default '',
  -- Billing. Set only by you (platform admin) or a payment webhook, never by the shop.
  plan              text    not null default 'trial' check (plan in ('trial','starter','pro','comp')),
  status            text    not null default 'active' check (status in ('active','past_due','canceled')),
  trial_ends_at     timestamptz not null default now() + interval '14 days',
  stripe_customer_id text,
  created_at        timestamptz not null default now()
);

-- ---------- Who works at which shop ----------
create table public.members (
  shop_id    uuid not null references public.shops on delete cascade,
  user_id    uuid not null references auth.users on delete cascade,
  role       text not null default 'staff' check (role in ('owner','staff')),
  email      text not null default '',
  name       text not null default '',
  created_at timestamptz not null default now(),
  primary key (shop_id, user_id)
);
create index members_user on public.members (user_id);

-- ---------- You, the BayBack operator ----------
create table public.platform_admins (user_id uuid primary key references auth.users on delete cascade);

-- ---------- Customers (belong to one shop) ----------
create table public.customers (
  id                uuid primary key default gen_random_uuid(),
  shop_id           uuid not null references public.shops on delete cascade,
  code              text not null,
  card_token        uuid unique not null default gen_random_uuid(),
  name              text not null check (length(trim(name)) between 1 and 100),
  phone             text not null default '',
  phone_digits      text generated always as (regexp_replace(phone, '\D', '', 'g')) stored,
  email             text not null default '',
  vehicle           text not null default '',
  mileage           int check (mileage >= 0),
  birthday          date,
  points            int not null default 0 check (points >= 0),
  visits            int not null default 0,
  spent             numeric(12,2) not null default 0,
  next_service_date date,
  next_service_note text not null default '',
  texts_ok          boolean not null default true,
  joined_at         timestamptz not null default now(),
  last_visit_at     timestamptz not null default now(),
  unique (shop_id, code)
);
create unique index customers_shop_phone on public.customers (shop_id, phone_digits) where phone_digits <> '';
create index customers_shop_last on public.customers (shop_id, last_visit_at desc);

create table public.activity (
  id          bigint generated always as identity primary key,
  shop_id     uuid not null references public.shops on delete cascade,
  customer_id uuid not null references public.customers on delete cascade,
  kind        text not null check (kind in ('join','earn','redeem','adjust')),
  points      int  not null,
  amount      numeric(12,2),
  note        text not null default '',
  staff_id    uuid references auth.users on delete set null,
  created_at  timestamptz not null default now()
);
create index activity_customer on public.activity (customer_id, created_at desc);
create index activity_shop on public.activity (shop_id, created_at desc);

-- ---------- Helpers ----------
create or replace function public.is_member(p_shop uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from members where shop_id = p_shop and user_id = auth.uid())
$$;
create or replace function public.is_shop_owner(p_shop uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from members where shop_id = p_shop and user_id = auth.uid() and role = 'owner')
$$;
create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from platform_admins where user_id = auth.uid())
$$;
-- A shop can use the counter tools while its trial runs or its subscription is paid.
create or replace function public.shop_active(p_shop uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from shops where id = p_shop
    and (plan = 'comp' or (status = 'active' and (plan <> 'trial' or trial_ends_at > now()))))
$$;
-- Staff gate used by every counter function.
create or replace function public.require_staff(p_shop uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member(p_shop) then raise exception 'staff_only'; end if;
  if not shop_active(p_shop) then raise exception 'subscription_inactive'; end if;
end $$;

create or replace function public.new_card_code(p_shop uuid) returns text
language plpgsql security definer set search_path = public as $$
declare c text; pre text;
begin
  select code_prefix into pre from shops where id = p_shop;
  loop
    c := pre || '-' || lpad((floor(random() * 90000) + 10000)::int::text, 5, '0');
    exit when not exists (select 1 from customers where shop_id = p_shop and code = c);
  end loop;
  return c;
end $$;

-- ---------- Row-level security ----------
alter table public.shops           enable row level security;
alter table public.members         enable row level security;
alter table public.platform_admins enable row level security;
alter table public.customers       enable row level security;
alter table public.activity        enable row level security;

create policy shops_read   on public.shops for select using (is_member(id) or is_platform_admin());
create policy shops_update on public.shops for update using (is_shop_owner(id)) with check (is_shop_owner(id));

create policy members_read   on public.members for select using (is_member(shop_id) or is_platform_admin());
create policy members_delete on public.members for delete using (is_shop_owner(shop_id) and user_id <> auth.uid());

create policy customers_read   on public.customers for select using (is_member(shop_id));
create policy customers_update on public.customers for update using (is_member(shop_id) and shop_active(shop_id)) with check (is_member(shop_id));
create policy customers_delete on public.customers for delete using (is_shop_owner(shop_id));

create policy activity_read on public.activity for select using (is_member(shop_id));

revoke all on public.shops, public.members, public.platform_admins, public.customers, public.activity from anon, authenticated;
grant select on public.shops to authenticated;
-- Owners may edit their program and contact details, but never plan, status, trial or slug.
grant update (name, code_prefix, points_per_dollar, reward_goal, reward_text, signup_bonus, phone, address) on public.shops to authenticated;
grant select, delete on public.members to authenticated;
grant select, delete on public.customers to authenticated;
grant update (name, phone, email, vehicle, mileage, birthday, next_service_date, next_service_note, texts_ok) on public.customers to authenticated;
grant select on public.activity to authenticated;

-- =====================================================================
-- Public functions (no login): the shop's join page and a customer's card
-- =====================================================================

create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'bonus', signup_bonus, 'phone', phone, 'address', address,
    'open', status <> 'canceled')
  from shops where slug = lower(p_slug)
$$;

create or replace function public.join_rewards(
  p_slug text, p_name text, p_phone text, p_email text default '', p_vehicle text default '',
  p_birthday date default null, p_texts_ok boolean default true
) returns json
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; d text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
begin
  select * into s from shops where slug = lower(p_slug);
  if s.id is null or s.status = 'canceled' then raise exception 'shop_not_found'; end if;
  if length(trim(coalesce(p_name,''))) = 0 then raise exception 'name_required'; end if;
  if length(d) < 10 then raise exception 'phone_required'; end if;
  if exists (select 1 from customers where shop_id = s.id and phone_digits = d) then raise exception 'already_member'; end if;
  insert into customers (shop_id, code, name, phone, email, vehicle, birthday, points, texts_ok)
  values (s.id, new_card_code(s.id), left(trim(p_name),100), left(trim(p_phone),30), left(trim(coalesce(p_email,'')),120),
          left(trim(coalesce(p_vehicle,'')),120), p_birthday, s.signup_bonus, coalesce(p_texts_ok,true))
  returning * into c;
  insert into activity (shop_id, customer_id, kind, points, note) values (s.id, c.id, 'join', s.signup_bonus, 'Welcome bonus');
  return json_build_object('token', c.card_token, 'code', c.code);
end $$;

create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'vehicle', c.vehicle,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text,
                              'rate', s.points_per_dollar, 'phone', s.phone, 'address', s.address),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;

-- =====================================================================
-- Shop owner functions
-- =====================================================================

-- A signed-in shop owner creates their shop. They become its owner and get a 14-day trial.
create or replace function public.create_shop(p_name text, p_slug text, p_phone text default '') returns public.shops
language plpgsql security definer set search_path = public as $$
declare s shops; e text; pre text;
begin
  if auth.uid() is null then raise exception 'not_logged_in'; end if;
  if (select count(*) from members where user_id = auth.uid() and role = 'owner') >= 5 then raise exception 'too_many_shops'; end if;
  if lower(p_slug) in ('www','app','admin','api','join','card','help','support','bayback','staff','login','signup') then raise exception 'slug_taken'; end if;
  if exists (select 1 from shops where slug = lower(p_slug)) then raise exception 'slug_taken'; end if;
  pre := upper(left(regexp_replace(p_name, '[^A-Za-z]', '', 'g') || 'BB', 2));
  insert into shops (name, slug, phone, code_prefix) values (trim(p_name), lower(p_slug), trim(coalesce(p_phone,'')), pre) returning * into s;
  select email into e from auth.users where id = auth.uid();
  insert into members (shop_id, user_id, role, email) values (s.id, auth.uid(), 'owner', coalesce(e,''));
  return s;
end $$;

-- Shops the signed-in person works at.
create or replace function public.my_shops() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', s.id, 'slug', s.slug, 'name', s.name, 'role', m.role,
    'plan', s.plan, 'status', s.status, 'trial_ends_at', s.trial_ends_at, 'active', shop_active(s.id)) order by s.created_at), '[]'::json)
  from members m join shops s on s.id = m.shop_id where m.user_id = auth.uid()
$$;

create or replace function public.add_staff(p_shop uuid, p_email text, p_name text default '') returns void
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then raise exception 'no_such_login'; end if;
  insert into members (shop_id, user_id, email, name) values (p_shop, u, lower(trim(p_email)), coalesce(p_name,''))
  on conflict (shop_id, user_id) do update set name = excluded.name;
end $$;

-- =====================================================================
-- Counter functions (staff of that shop, while the shop is active)
-- =====================================================================

create or replace function public.staff_add_customer(
  p_shop uuid, p_name text, p_phone text, p_email text default '', p_vehicle text default '',
  p_mileage int default null, p_birthday date default null
) returns public.customers
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; d text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
begin
  perform require_staff(p_shop);
  if length(trim(coalesce(p_name,''))) = 0 then raise exception 'name_required'; end if;
  if d <> '' and exists (select 1 from customers where shop_id = p_shop and phone_digits = d) then raise exception 'already_member'; end if;
  select * into s from shops where id = p_shop;
  insert into customers (shop_id, code, name, phone, email, vehicle, mileage, birthday, points)
  values (p_shop, new_card_code(p_shop), trim(p_name), trim(coalesce(p_phone,'')), trim(coalesce(p_email,'')),
          trim(coalesce(p_vehicle,'')), p_mileage, p_birthday, s.signup_bonus)
  returning * into c;
  insert into activity (shop_id, customer_id, kind, points, note, staff_id) values (p_shop, c.id, 'join', s.signup_bonus, 'Welcome bonus', auth.uid());
  return c;
end $$;

create or replace function public.add_job(p_customer uuid, p_amount numeric, p_note text default '', p_mileage int default null)
returns public.customers
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; pts int; sid uuid;
begin
  select shop_id into sid from customers where id = p_customer;
  if sid is null then raise exception 'no_such_customer'; end if;
  perform require_staff(sid);
  if p_amount is null or p_amount <= 0 or p_amount > 100000 then raise exception 'bad_amount'; end if;
  select * into s from shops where id = sid;
  pts := floor(p_amount * s.points_per_dollar);
  update customers set points = points + pts, visits = visits + 1, spent = spent + p_amount,
         last_visit_at = now(), mileage = coalesce(p_mileage, mileage)
  where id = p_customer returning * into c;
  insert into activity (shop_id, customer_id, kind, points, amount, note, staff_id)
  values (sid, c.id, 'earn', pts, p_amount, coalesce(nullif(trim(p_note),''),'Service'), auth.uid());
  return c;
end $$;

create or replace function public.redeem_reward(p_customer uuid) returns public.customers
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; sid uuid;
begin
  select shop_id into sid from customers where id = p_customer;
  if sid is null then raise exception 'no_such_customer'; end if;
  perform require_staff(sid);
  select * into s from shops where id = sid;
  update customers set points = points - s.reward_goal where id = p_customer and points >= s.reward_goal returning * into c;
  if c.id is null then raise exception 'not_enough_points'; end if;
  insert into activity (shop_id, customer_id, kind, points, note, staff_id)
  values (sid, c.id, 'redeem', -s.reward_goal, 'Redeemed: ' || s.reward_text, auth.uid());
  return c;
end $$;

create or replace function public.adjust_points(p_customer uuid, p_points int, p_note text) returns public.customers
language plpgsql security definer set search_path = public as $$
declare c customers; sid uuid;
begin
  select shop_id into sid from customers where id = p_customer;
  if sid is null then raise exception 'no_such_customer'; end if;
  if not is_shop_owner(sid) then raise exception 'owner_only'; end if;
  perform require_staff(sid);
  update customers set points = greatest(0, points + p_points) where id = p_customer returning * into c;
  insert into activity (shop_id, customer_id, kind, points, note, staff_id)
  values (sid, c.id, 'adjust', p_points, coalesce(nullif(trim(p_note),''),'Correction'), auth.uid());
  return c;
end $$;

-- =====================================================================
-- Platform admin (you): see every shop and set its plan
-- Make yourself admin once:  insert into platform_admins select id from auth.users where email = 'you@example.com';
-- =====================================================================

create or replace function public.admin_shops() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_platform_admin() then raise exception 'admin_only'; end if;
  return (select coalesce(json_agg(x order by x.created_at desc), '[]'::json) from (
    select s.id, s.name, s.slug, s.plan, s.status, s.trial_ends_at, s.created_at, s.phone,
      (select email from members m where m.shop_id = s.id and role = 'owner' limit 1) as owner_email,
      (select count(*) from customers c where c.shop_id = s.id) as customers,
      (select count(*) from activity a where a.shop_id = s.id and a.kind = 'earn' and a.created_at > now() - interval '30 days') as jobs_30d
    from shops s) x);
end $$;

create or replace function public.admin_set_plan(p_shop uuid, p_plan text, p_status text, p_trial_days int default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_platform_admin() then raise exception 'admin_only'; end if;
  update shops set plan = p_plan, status = p_status,
    trial_ends_at = case when p_trial_days is null then trial_ends_at else now() + make_interval(days => p_trial_days) end
  where id = p_shop;
end $$;

-- Who can call what
revoke execute on all functions in schema public from public, anon;
grant execute on function public.get_shop(text), public.join_rewards(text,text,text,text,text,date,boolean), public.get_card(uuid) to anon, authenticated;
grant execute on function public.is_member(uuid), public.is_shop_owner(uuid), public.is_platform_admin(), public.shop_active(uuid),
  public.create_shop(text,text,text), public.my_shops(), public.add_staff(uuid,text,text),
  public.staff_add_customer(uuid,text,text,text,text,int,date), public.add_job(uuid,numeric,text,int),
  public.redeem_reward(uuid), public.adjust_points(uuid,int,text), public.admin_shops(), public.admin_set_plan(uuid,text,text,int)
  to authenticated;

-- Updates (also run on new installs)
-- BayBack update 002: Google review link for each shop.
-- Safe to run more than once.
alter table public.shops add column if not exists review_url text not null default '';
do $$ begin
  alter table public.shops add constraint shops_review_url_check check (review_url = '' or review_url ~ '^https://');
exception when duplicate_object then null; end $$;
grant update (review_url) on public.shops to authenticated;

create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'bonus', signup_bonus, 'phone', phone, 'address', address,
    'review_url', review_url, 'open', status <> 'canceled')
  from shops where slug = lower(p_slug)
$$;

create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'vehicle', c.vehicle,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text,
                              'rate', s.points_per_dollar, 'phone', s.phone, 'address', s.address, 'review_url', s.review_url),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;

revoke execute on function public.get_shop(text), public.get_card(uuid) from public;
grant execute on function public.get_shop(text), public.get_card(uuid) to anon, authenticated;

-- BayBack update 003: shop logo, card theme and brand color.
-- Safe to run more than once.
alter table public.shops add column if not exists logo_url   text not null default '';
alter table public.shops add column if not exists card_theme text not null default 'classic';
alter table public.shops add column if not exists card_color text not null default '#d7262b';
do $$ begin
  alter table public.shops add constraint shops_logo_url_check check (logo_url = '' or logo_url ~ '^https://');
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.shops add constraint shops_card_theme_check check (card_theme in ('classic','racing','carbon','checkered','tread','blueprint','steel'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.shops add constraint shops_card_color_check check (card_color ~ '^#[0-9a-fA-F]{6}$');
exception when duplicate_object then null; end $$;
grant update (logo_url, card_theme, card_color) on public.shops to authenticated;

create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'bonus', signup_bonus, 'phone', phone, 'address', address,
    'review_url', review_url, 'logo_url', logo_url, 'card_theme', card_theme, 'card_color', card_color,
    'open', status <> 'canceled')
  from shops where slug = lower(p_slug)
$$;

create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'vehicle', c.vehicle,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text,
                              'rate', s.points_per_dollar, 'phone', s.phone, 'address', s.address, 'review_url', s.review_url,
                              'logo_url', s.logo_url, 'card_theme', s.card_theme, 'card_color', s.card_color),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;

revoke execute on function public.get_shop(text), public.get_card(uuid) from public;
grant execute on function public.get_shop(text), public.get_card(uuid) to anon, authenticated;

-- Logo files: a public "logos" folder. Each shop's owner may only add or remove files in their own shop's folder.
do $$ begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('logos', 'logos', true, 1048576, array['image/png','image/jpeg','image/webp'])
    on conflict (id) do update set public = true, file_size_limit = 1048576, allowed_mime_types = array['image/png','image/jpeg','image/webp'];

    drop policy if exists "bayback logos owner insert" on storage.objects;
    create policy "bayback logos owner insert" on storage.objects for insert to authenticated
      with check (bucket_id = 'logos' and (storage.foldername(name))[1] in
        (select shop_id::text from public.members where user_id = auth.uid() and role = 'owner'));
    drop policy if exists "bayback logos owner delete" on storage.objects;
    create policy "bayback logos owner delete" on storage.objects for delete to authenticated
      using (bucket_id = 'logos' and (storage.foldername(name))[1] in
        (select shop_id::text from public.members where user_id = auth.uid() and role = 'owner'));
  end if;
end $$;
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
  ('site_url', 'https://bayback.app/'),
  ('sender_email', 'rewards@bayback.app'),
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
-- BayBack update 005: customers can update their own contact details from their card.
-- Safe to run more than once.

-- The card shows the customer their own phone and email so they can edit them.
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
                              'stamp_on', s.stamp_on, 'stamp_goal', s.stamp_goal, 'stamp_reward', s.stamp_reward),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, stamps, service, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;

-- The customer edits their own details. The private card link (token) is the proof it's them.
create or replace function public.update_my_card(p_token uuid, p_name text, p_phone text, p_email text,
  p_vehicle text, p_emails_ok boolean default null, p_texts_ok boolean default null)
returns json
language plpgsql security definer set search_path = public as $$
declare c customers; d text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); em text := lower(trim(coalesce(p_email,'')));
begin
  select * into c from customers where card_token = p_token;
  if c.id is null then raise exception 'card_not_found'; end if;
  if length(trim(coalesce(p_name,''))) = 0 then raise exception 'name_required'; end if;
  if length(d) < 10 then raise exception 'phone_required'; end if;
  if em <> '' and em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad_email'; end if;
  if exists (select 1 from customers where shop_id = c.shop_id and phone_digits = d and id <> c.id) then raise exception 'phone_in_use'; end if;
  update customers set name = left(trim(p_name), 100), phone = left(trim(p_phone), 30), email = left(em, 120),
         vehicle = left(trim(coalesce(p_vehicle,'')), 120),
         emails_ok = coalesce(p_emails_ok, emails_ok), texts_ok = coalesce(p_texts_ok, texts_ok)
  where id = c.id;
  return get_card(p_token);
end $$;

revoke execute on function public.get_card(uuid), public.update_my_card(uuid,text,text,text,text,boolean,boolean) from public;
grant execute on function public.get_card(uuid), public.update_my_card(uuid,text,text,text,text,boolean,boolean) to anon, authenticated;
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
-- BayBack update 007: online booking link for each shop.
-- Safe to run more than once.
alter table public.shops add column if not exists booking_url text not null default '';
do $$ begin
  alter table public.shops add constraint shops_booking_url_check check (booking_url = '' or (booking_url ~ '^https://' and length(booking_url) <= 500));
exception when duplicate_object then null; end $$;
grant update (booking_url) on public.shops to authenticated;

create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'bonus', signup_bonus, 'phone', phone, 'address', address,
    'review_url', review_url, 'logo_url', logo_url, 'card_theme', card_theme, 'card_color', card_color,
    'booking_url', booking_url, 'stamp_on', stamp_on, 'stamp_goal', stamp_goal, 'stamp_reward', stamp_reward, 'reminders_on', reminders_on,
    'open', status <> 'canceled')
  from shops where slug = lower(p_slug)
$$;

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
                              'booking_url', s.booking_url),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, stamps, service, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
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
    || case when s.booking_url ~ '^https://' then '<a href="' || bb_html(s.booking_url) || '" style="display:inline-block;background:' || col || ';color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 8px 10px 0">Book online</a>' else '' end
    || case when s.phone <> '' then '<a href="tel:' || regexp_replace(s.phone, '[^0-9+]', '', 'g') || '" style="display:inline-block;background:' || case when s.booking_url ~ '^https://' then '#ffffff;color:#16181d;border:2px solid #16181d' else col || ';color:#ffffff' end || ';text-decoration:none;font-weight:700;font-size:16px;padding:12px 22px;border-radius:12px;margin:0 8px 10px 0">Call: ' || bb_html(s.phone) || '</a>' else '' end
    || '<a href="' || card || '" style="display:inline-block;background:#16181d;color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 0 10px">See my rewards card</a>'
    || '</div>'
    || '<div style="padding:16px 24px 22px;font-size:12px;line-height:1.5;color:#5a6372">'
    || bb_html(s.name) || case when s.address <> '' then ' · ' || bb_html(s.address) else '' end
    || '<br>You get this because you are a rewards member. <a href="' || unsub || '" style="color:#5a6372">Stop these emails</a>.'
    || '<br>Sent with BayBack</div></div></div>';
  return json_build_object('subject', subj, 'html', body);
end $$;


revoke execute on function public.get_shop(text), public.get_card(uuid), public.bb_reminder_email(public.shops, public.customers, boolean) from public, anon, authenticated;
grant execute on function public.get_shop(text), public.get_card(uuid) to anon, authenticated;
-- BayBack update 008: reminders for each kind of service (oil change, inspection, tires...).
-- Each shop picks which services get reminders, after how many months, and an optional message.
-- Safe to run more than once.

-- ---------- What the shop wants ----------
create table if not exists public.service_rules (
  shop_id  uuid not null references public.shops on delete cascade,
  service  text not null,
  remind   boolean not null default false,
  months   int  not null default 6 check (months between 1 and 60),
  message  text not null default '' check (length(message) <= 200),
  primary key (shop_id, service)
);
alter table public.service_rules enable row level security;
revoke all on public.service_rules from anon, authenticated;
grant select, insert, update on public.service_rules to authenticated;
drop policy if exists service_rules_read on public.service_rules;
create policy service_rules_read on public.service_rules for select using (is_member(shop_id));
drop policy if exists service_rules_insert on public.service_rules;
create policy service_rules_insert on public.service_rules for insert with check (is_shop_owner(shop_id) and service = any(bb_services()));
drop policy if exists service_rules_update on public.service_rules;
create policy service_rules_update on public.service_rules for update using (is_shop_owner(shop_id)) with check (is_shop_owner(shop_id) and service = any(bb_services()));

-- Starting settings for a shop.
create or replace function public.bb_seed_rules(p_shop uuid) returns void
language sql security definer set search_path = public as $$
  insert into service_rules (shop_id, service, remind, months)
  select p_shop, v.service, v.remind, case when v.service = 'Oil change' then coalesce((select oil_months from shops where id = p_shop), 3) else v.months end
  from (values ('Oil change', true, 3), ('Inspection', true, 12), ('Tires', false, 6), ('Brakes', false, 12),
               ('Alignment', false, 12), ('Battery', false, 24), ('A/C', false, 12), ('Transmission', false, 24)) v(service, remind, months)
  on conflict do nothing
$$;
do $$ begin perform bb_seed_rules(id) from shops; end $$;

create or replace function public.bb_shop_seed() returns trigger
language plpgsql security definer set search_path = public as $$
begin perform bb_seed_rules(new.id); return new; end $$;
drop trigger if exists shops_seed_rules on public.shops;
create trigger shops_seed_rules after insert on public.shops for each row execute function public.bb_shop_seed();

-- ---------- What each customer has coming up ----------
create table if not exists public.customer_due (
  customer_id  uuid not null references public.customers on delete cascade,
  shop_id      uuid not null references public.shops on delete cascade,
  service      text not null,
  due_date     date not null,
  emailed_at   timestamptz,
  pushed_at    timestamptz,
  primary key (customer_id, service)
);
create index if not exists customer_due_date on public.customer_due (due_date);
alter table public.customer_due enable row level security;
revoke all on public.customer_due from anon, authenticated;
grant select, delete on public.customer_due to authenticated;
drop policy if exists customer_due_read on public.customer_due;
create policy customer_due_read on public.customer_due for select using (is_member(shop_id));
drop policy if exists customer_due_delete on public.customer_due;
create policy customer_due_delete on public.customer_due for delete using (is_member(shop_id));

-- Carry over oil changes already scheduled by update 004.
insert into customer_due (customer_id, shop_id, service, due_date, emailed_at, pushed_at)
select id, shop_id, 'Oil change', next_service_date,
       case when last_reminder_at >= last_visit_at then last_reminder_at end,
       case when last_push_at >= last_visit_at then last_push_at end
from customers where next_service_date is not null and next_service_note ilike '%oil%'
on conflict do nothing;

-- Keep the card's "Next service" showing the soonest one.
create or replace function public.bb_sync_next(p_customer uuid) returns void
language sql security definer set search_path = public as $$
  update customers c set next_service_date = d.due_date, next_service_note = d.service
  from (select due_date, service from customer_due where customer_id = p_customer order by due_date limit 1) d
  where c.id = p_customer
$$;

-- Sentence-friendly names.
create or replace function public.bb_svc_phrase(p text) returns text
language sql immutable as $$
  select case p when 'Oil change' then 'oil change' when 'Tires' then 'tire rotation' when 'Inspection' then 'inspection'
    when 'Brakes' then 'brake check' when 'Alignment' then 'alignment check' when 'Battery' then 'battery check'
    when 'A/C' then 'A/C service' when 'Diagnostics' then 'check-up' when 'Engine' then 'engine service'
    when 'Transmission' then 'transmission service' else 'service visit' end
$$;

-- ---------- Logging a visit now schedules that service's next reminder ----------
create or replace function public.add_service(p_customer uuid, p_service text, p_amount numeric default null,
  p_note text default '', p_mileage int default null)
returns public.customers
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; sid uuid; pts int := 0; st int := 0; svc text := trim(coalesce(p_service,'')); nt text; r service_rules;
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
         spent = spent + coalesce(p_amount, 0), last_visit_at = now(), mileage = coalesce(p_mileage, mileage)
  where id = p_customer returning * into c;
  insert into activity (shop_id, customer_id, kind, points, amount, note, service, stamps, staff_id)
  values (sid, c.id, 'earn', pts, p_amount, nt, svc, st, auth.uid());
  select * into r from service_rules where shop_id = sid and service = svc;
  if r.remind then
    insert into customer_due (customer_id, shop_id, service, due_date)
    values (c.id, sid, svc, (current_date + make_interval(months => r.months))::date)
    on conflict (customer_id, service) do update set due_date = excluded.due_date, emailed_at = null, pushed_at = null;
    perform bb_sync_next(c.id);
    select * into c from customers where id = c.id;
  end if;
  return c;
end $$;

-- ---------- One reminder email for one service ----------
create or replace function public.bb_service_email(s public.shops, c public.customers, p_service text, p_due date, p_message text, p_test boolean default false)
returns json
language plpgsql stable security definer set search_path = public as $$
declare site text := bb_setting('site_url'); card text; unsub text; col text := coalesce(nullif(s.card_color,''), '#d7262b');
  first text := split_part(trim(c.name), ' ', 1); due text; body text; subj text; logo text := ''; offer text := ''; extra text := '';
  phrase text := bb_svc_phrase(p_service); intro text; book boolean := s.booking_url ~ '^https://';
begin
  card  := site || 'card.html?t=' || c.card_token;
  unsub := card || '&unsub=1';
  due := case when p_due < current_date then 'overdue' when p_due = current_date then 'due today'
              else 'due ' || to_char(p_due, 'FMMonth FMDD') end;
  subj := case when p_test then '[Test] ' else '' end || 'Your ' || phrase || ' is ' || due || ' · ' || s.name;
  if s.logo_url ~ '^https://' then
    logo := '<img src="' || bb_html(s.logo_url) || '" alt="" width="44" height="44" style="width:44px;height:44px;border-radius:10px;background:#fff;object-fit:contain;vertical-align:middle;margin-right:12px">';
  end if;
  intro := coalesce(nullif(trim(p_message), ''), case when p_service = 'Oil change'
    then 'Regular oil changes keep your engine healthy and help avoid bigger repairs.'
    else 'Staying on schedule keeps your car safe and helps avoid bigger repairs.' end);
  if trim(s.reminder_offer) <> '' then
    offer := '<div style="margin:0 0 22px;padding:14px 16px;border:2px dashed ' || col || ';border-radius:12px;font-size:16px;font-weight:700">' || bb_html(s.reminder_offer) || '</div>';
  end if;
  if p_service = 'Oil change' and s.stamp_on then
    extra := '<p style="font-size:14px;color:#5a6372;margin:0 0 18px">Oil change stamps: <b style="color:#16181d">' || least(coalesce(c.stamps,0), s.stamp_goal) || ' of ' || s.stamp_goal ||
      '</b> toward ' || bb_html(s.stamp_reward) || '.</p>';
  end if;
  body := '<div style="background:#f2f3f5;padding:24px 12px;font-family:Arial,Helvetica,sans-serif;color:#16181d">'
    || '<div style="max-width:480px;margin:0 auto;background:#ffffff;border-radius:16px;overflow:hidden">'
    || '<div style="background:' || col || ';color:#ffffff;padding:20px 24px;font-size:20px;font-weight:800">' || logo || bb_html(s.name) || '</div>'
    || '<div style="padding:24px 24px 8px"><h1 style="font-size:22px;margin:0 0 10px">Hi ' || bb_html(first) || ', your ' || bb_html(phrase) || ' is ' || due || '</h1>'
    || '<p style="font-size:16px;line-height:1.5;margin:0 0 18px">Time to bring your ' || bb_html(coalesce(nullif(c.vehicle,''), 'vehicle')) || ' in. ' || bb_html(intro) || '</p>'
    || offer || extra
    || case when book then '<a href="' || bb_html(s.booking_url) || '" style="display:inline-block;background:' || col || ';color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 8px 10px 0">Book online</a>' else '' end
    || case when s.phone <> '' then '<a href="tel:' || regexp_replace(s.phone, '[^0-9+]', '', 'g') || '" style="display:inline-block;background:'
         || case when book then '#ffffff;color:#16181d;border:2px solid #16181d' else col || ';color:#ffffff' end
         || ';text-decoration:none;font-weight:700;font-size:16px;padding:12px 22px;border-radius:12px;margin:0 8px 10px 0">' || case when book then 'Call: ' else 'Call to book: ' end || bb_html(s.phone) || '</a>' else '' end
    || '<a href="' || card || '" style="display:inline-block;background:#16181d;color:#ffffff;text-decoration:none;font-weight:700;font-size:16px;padding:14px 24px;border-radius:12px;margin:0 0 10px">See my rewards card</a>'
    || '</div>'
    || '<div style="padding:16px 24px 22px;font-size:12px;line-height:1.5;color:#5a6372">'
    || bb_html(s.name) || case when s.address <> '' then ' · ' || bb_html(s.address) else '' end
    || '<br>You get this because you are a rewards member. <a href="' || unsub || '" style="color:#5a6372">Stop these emails</a>.'
    || '<br>Sent with BayBack</div></div></div>';
  return json_build_object('subject', subj, 'html', body);
end $$;

-- ---------- Daily: email for each service coming due ----------
create or replace function public.send_due_reminders(p_limit int default 250) returns int
language plpgsql security definer set search_path = public as $$
declare r record; e json; n int := 0; rid bigint; owner_email text;
begin
  for r in
    select c, s, d.service, d.due_date, sr.message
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

-- ---------- Daily: phone notification for each service coming due ----------
create or replace function public.send_push_reminders(p_limit int default 500) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; due text;
begin
  for r in
    select c.id, c.name, c.vehicle, d.service, d.due_date, s.name as shop
    from customer_due d
    join customers c on c.id = d.customer_id
    join shops s on s.id = d.shop_id
    join service_rules sr on sr.shop_id = d.shop_id and sr.service = d.service and sr.remind
    where s.reminders_on and shop_active(s.id)
      and exists (select 1 from push_subs p where p.customer_id = c.id)
      and d.due_date between current_date - 30 and current_date + 7
      and d.pushed_at is null
    order by d.due_date limit p_limit
  loop
    due := case when r.due_date < current_date then 'overdue' when r.due_date = current_date then 'due today'
                else 'due ' || to_char(r.due_date, 'FMMon FMDD') end;
    perform bb_queue_push(r.id, r.shop, 'Hi ' || split_part(trim(r.name), ' ', 1) || ', your ' || bb_svc_phrase(r.service) || ' is ' || due
      || case when r.vehicle <> '' then ' for your ' || r.vehicle else '' end || '. Tap to book.', 'due-' || r.service);
    update customer_due set pushed_at = now() where customer_id = r.id and service = r.service;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
  return n;
end $$;

-- ---------- Owner: sample email for any service ----------
create or replace function public.send_test_reminder(p_shop uuid, p_service text default 'Oil change') returns text
language plpgsql security definer set search_path = public as $$
declare s shops; c customers; e json; to_email text; rid bigint; msg text;
begin
  if not is_shop_owner(p_shop) then raise exception 'owner_only'; end if;
  if not (p_service = any(bb_services())) then raise exception 'bad_service'; end if;
  if (select count(*) from email_log where shop_id = p_shop and kind = 'test' and created_at > now() - interval '1 hour') >= 5 then raise exception 'too_many_tests'; end if;
  select * into s from shops where id = p_shop;
  select message into msg from service_rules where shop_id = p_shop and service = p_service;
  select email into to_email from auth.users where id = auth.uid();
  c.name := 'Sample Customer'; c.vehicle := '2018 Honda Civic'; c.card_token := gen_random_uuid(); c.stamps := least(3, s.stamp_goal - 1);
  e := bb_service_email(s, c, p_service, current_date + 5, coalesce(msg, ''), true);
  rid := bb_send(s, to_email, 'Shop owner', e->>'subject', e->>'html', to_email);
  if rid is null then raise exception 'email_not_set_up'; end if;
  insert into email_log (shop_id, to_email, kind, request_id) values (p_shop, to_email, 'test', rid);
  return to_email;
end $$;

revoke execute on function public.bb_seed_rules(uuid), public.bb_shop_seed(), public.bb_sync_next(uuid), public.bb_svc_phrase(text),
  public.add_service(uuid,text,numeric,text,int),
  public.bb_service_email(public.shops, public.customers, text, date, text, boolean), public.send_due_reminders(int), public.send_push_reminders(int),
  public.send_test_reminder(uuid,text) from public, anon, authenticated;
grant execute on function public.add_service(uuid,text,numeric,text,int), public.send_test_reminder(uuid,text) to authenticated;
drop function if exists public.send_test_reminder(uuid);
-- BayBack update 009: a menu of rewards (several point levels per shop).
-- Safe to run more than once.
create table if not exists public.reward_tiers (
  id       bigint generated always as identity primary key,
  shop_id  uuid not null references public.shops on delete cascade,
  points   int  not null check (points between 1 and 10000000),
  title    text not null check (length(trim(title)) between 1 and 80)
);
create index if not exists reward_tiers_shop on public.reward_tiers (shop_id, points);
alter table public.reward_tiers enable row level security;
revoke all on public.reward_tiers from anon, authenticated;
grant select, insert, update, delete on public.reward_tiers to authenticated;
grant usage on sequence public.reward_tiers_id_seq to authenticated;
drop policy if exists reward_tiers_read on public.reward_tiers;
create policy reward_tiers_read on public.reward_tiers for select using (is_member(shop_id));
drop policy if exists reward_tiers_ins on public.reward_tiers;
create policy reward_tiers_ins on public.reward_tiers for insert with check (is_shop_owner(shop_id));
drop policy if exists reward_tiers_upd on public.reward_tiers;
create policy reward_tiers_upd on public.reward_tiers for update using (is_shop_owner(shop_id)) with check (is_shop_owner(shop_id));
drop policy if exists reward_tiers_del on public.reward_tiers;
create policy reward_tiers_del on public.reward_tiers for delete using (is_shop_owner(shop_id)
  and (select count(*) from reward_tiers t where t.shop_id = reward_tiers.shop_id) > 1);

-- Every shop starts with its current reward as the first level.
insert into reward_tiers (shop_id, points, title)
select id, reward_goal, reward_text from shops s where not exists (select 1 from reward_tiers t where t.shop_id = s.id);

create or replace function public.bb_tiers(p_shop uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'points', points, 'title', title) order by points, id), '[]'::json)
  from reward_tiers where shop_id = p_shop
$$;

-- Keep the shop's "first reward" (used by older screens, texts and the poster) = the cheapest level.
create or replace function public.bb_sync_first_tier() returns trigger
language plpgsql security definer set search_path = public as $$
declare sid uuid := coalesce(new.shop_id, old.shop_id); t reward_tiers;
begin
  select * into t from reward_tiers where shop_id = sid order by points, id limit 1;
  if t.id is not null then update shops set reward_goal = t.points, reward_text = t.title where id = sid;
  elsif exists (select 1 from shops where id = sid) then  -- never leave a shop with no reward
    insert into reward_tiers (shop_id, points, title) select id, reward_goal, reward_text from shops where id = sid;
  end if;
  return null;
end $$;
drop trigger if exists reward_tiers_sync on public.reward_tiers;
create trigger reward_tiers_sync after insert or update or delete on public.reward_tiers
  for each row execute function public.bb_sync_first_tier();

-- New shops get a first level too.
create or replace function public.bb_shop_seed() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform bb_seed_rules(new.id);
  insert into reward_tiers (shop_id, points, title) values (new.id, new.reward_goal, new.reward_text);
  return new;
end $$;

-- Redeem one level from the menu.
create or replace function public.redeem_tier(p_customer uuid, p_tier bigint) returns public.customers
language plpgsql security definer set search_path = public as $$
declare c customers; sid uuid; t reward_tiers;
begin
  select shop_id into sid from customers where id = p_customer;
  if sid is null then raise exception 'no_such_customer'; end if;
  perform require_staff(sid);
  select * into t from reward_tiers where id = p_tier and shop_id = sid;
  if t.id is null then raise exception 'no_such_reward'; end if;
  update customers set points = points - t.points where id = p_customer and points >= t.points returning * into c;
  if c.id is null then raise exception 'not_enough_points'; end if;
  insert into activity (shop_id, customer_id, kind, points, note, staff_id)
  values (sid, c.id, 'redeem', -t.points, 'Redeemed: ' || t.title, auth.uid());
  return c;
end $$;

-- Reward notifications: tell the customer about the best level they just reached.
create or replace function public.bb_reward_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare s shops; n int := 0; t reward_tiers;
begin
  if not exists (select 1 from push_subs where customer_id = new.id) then return new; end if;
  select * into s from shops where id = new.shop_id;
  if s.stamp_on and new.stamps >= s.stamp_goal and old.stamps < s.stamp_goal then
    n := n + bb_queue_push(new.id, s.name, 'Your next oil change is on us: ' || s.stamp_reward || '. Mention it at the counter!', 'reward-stamps');
  end if;
  if new.points > old.points then
    select * into t from reward_tiers where shop_id = new.shop_id and points <= new.points and points > old.points order by points desc limit 1;
    if t.id is not null then
      n := n + bb_queue_push(new.id, s.name, 'You earned ' || t.title || '! Mention it on your next visit.', 'reward-points');
    end if;
  end if;
  if n > 0 then perform bb_kick_push(); end if;
  return new;
end $$;

create or replace function public.get_shop(p_slug text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', name, 'slug', slug, 'rate', points_per_dollar, 'goal', reward_goal,
    'reward', reward_text, 'bonus', signup_bonus, 'phone', phone, 'address', address,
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
    'emails_ok', c.emails_ok, 'has_email', c.email <> '',
    'shop', json_build_object('name', s.name, 'slug', s.slug, 'goal', s.reward_goal, 'reward', s.reward_text,
                              'rate', s.points_per_dollar, 'phone', s.phone, 'address', s.address, 'review_url', s.review_url,
                              'logo_url', s.logo_url, 'card_theme', s.card_theme, 'card_color', s.card_color,
                              'stamp_on', s.stamp_on, 'stamp_goal', s.stamp_goal, 'stamp_reward', s.stamp_reward,
                              'booking_url', s.booking_url, 'tiers', bb_tiers(s.id)),
    'history', coalesce((select json_agg(h order by h.created_at desc) from
                 (select kind, points, stamps, service, note, created_at from activity a where a.customer_id = c.id
                  order by created_at desc limit 15) h), '[]'::json))
  from customers c join shops s on s.id = c.shop_id
  where c.card_token = p_token
$$;


revoke execute on function public.bb_tiers(uuid), public.bb_sync_first_tier(), public.bb_shop_seed(), public.redeem_tier(uuid,bigint),
  public.bb_reward_push(), public.get_shop(text), public.get_card(uuid) from public, anon, authenticated;
grant execute on function public.get_shop(text), public.get_card(uuid) to anon, authenticated;
grant execute on function public.redeem_tier(uuid,bigint) to authenticated;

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

-- BayBack update 012: add the founding plan ($39/month for the first shops).
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.shops'::regclass and contype = 'c'
           and pg_get_constraintdef(oid) like '%plan%' and pg_get_constraintdef(oid) like '%starter%' loop
    execute format('alter table public.shops drop constraint %I', c);
  end loop;
end $$;
alter table public.shops add constraint shops_plan_check check (plan in ('trial','founding','starter','pro','comp'));

-- BayBack update 013: Spanish for customers (cards, emails, phone notifications).
-- Safe to run more than once.
alter table public.customers add column if not exists lang text not null default 'en';
alter table public.customers drop constraint if exists customers_lang_check;
alter table public.customers add constraint customers_lang_check check (lang in ('en','es'));

create or replace function public.bb_t(p_lang text, p_en text, p_es text) returns text
language sql immutable as $$ select case when p_lang = 'es' then p_es else p_en end $$;

create or replace function public.bb_fecha(d date) returns text
language sql immutable as $$
  select extract(day from d)::int || ' de ' || (array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])[extract(month from d)::int]
$$;

create or replace function public.bb_svc_es(p text) returns text
language sql immutable as $$
  select case p when 'Oil change' then 'cambio de aceite' when 'Tires' then 'rotación de llantas' when 'Inspection' then 'inspección'
    when 'Brakes' then 'revisión de frenos' when 'Alignment' then 'revisión de alineación' when 'Battery' then 'revisión de batería'
    when 'A/C' then 'servicio de aire acondicionado' when 'Diagnostics' then 'revisión general' when 'Engine' then 'servicio de motor'
    when 'Transmission' then 'servicio de transmisión' else 'servicio' end
$$;

-- The customer's language, from their card (emails and notifications follow it).
create or replace function public.set_card_lang(p_token uuid, p_lang text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if p_lang not in ('en','es') then raise exception 'bad_lang'; end if;
  update customers set lang = p_lang where card_token = p_token;
  return found;
end $$;

create or replace function public.get_card(p_token uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', c.name, 'code', c.code, 'points', c.points, 'stamps', c.stamps, 'vehicle', c.vehicle,
    'phone', c.phone, 'email', c.email, 'texts_ok', c.texts_ok,
    'next_service_date', c.next_service_date, 'next_service_note', c.next_service_note, 'visits', c.visits,
    'emails_ok', c.emails_ok, 'lang', c.lang, 'has_email', c.email <> '',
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
  if trim(s.reminder_offer) <> '' then
    offer := '<div style="margin:0 0 22px;padding:14px 16px;border:2px dashed ' || col || ';border-radius:12px;font-size:16px;font-weight:700">' || bb_html(s.reminder_offer) || '</div>';
  end if;
  if p_service = 'Oil change' and s.stamp_on then
    extra := '<p style="font-size:14px;color:#5a6372;margin:0 0 18px">' || bb_t(c.lang, 'Oil change stamps: ', 'Sellos de cambio de aceite: ') || '<b style="color:#16181d">' || least(coalesce(c.stamps,0), s.stamp_goal) || bb_t(c.lang, ' of ', ' de ') || s.stamp_goal ||
      '</b>' || bb_t(c.lang, ' toward ', ' para ') || bb_html(s.stamp_reward) || '.</p>';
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

create or replace function public.bb_offer_email(s public.shops, c public.customers, k public.campaigns) returns json
language plpgsql stable security definer set search_path = public as $$
declare site text := bb_setting('site_url'); card text; unsub text; col text := coalesce(nullif(s.card_color,''), '#d7262b');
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
    || '<h1 style="font-size:24px;margin:0 0 12px">' || bb_html(k.title) || '</h1>'
    || case when trim(k.body) <> '' then '<p style="font-size:16px;line-height:1.5;margin:0 0 18px">' || replace(bb_html(k.body), E'\n', '<br>') || '</p>' else '' end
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
  return json_build_object('subject', k.title || ' · ' || s.name, 'html', body);
end $$;

create or replace function public.send_push_reminders(p_limit int default 500) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; due text;
begin
  for r in
    select c.id, c.name, c.vehicle, c.lang, d.service, d.due_date, s.name as shop
    from customer_due d
    join customers c on c.id = d.customer_id
    join shops s on s.id = d.shop_id
    join service_rules sr on sr.shop_id = d.shop_id and sr.service = d.service and sr.remind
    where s.reminders_on and shop_active(s.id)
      and exists (select 1 from push_subs p where p.customer_id = c.id)
      and d.due_date between current_date - 30 and current_date + 7
      and d.pushed_at is null
    order by d.due_date limit p_limit
  loop
    if r.lang = 'es' then
      due := case when r.due_date < current_date then 'ya venció' when r.due_date = current_date then 'vence hoy'
                  else 'vence el ' || bb_fecha(r.due_date) end;
      perform bb_queue_push(r.id, r.shop, 'Hola ' || split_part(trim(r.name), ' ', 1) || ', '
        || case when r.vehicle <> '' then 'a su ' || r.vehicle || ' le toca ' else 'le toca su ' end || bb_svc_es(r.service)
        || ' (' || due || '). Toque para reservar.', 'due-' || r.service);
    else
      due := case when r.due_date < current_date then 'overdue' when r.due_date = current_date then 'due today'
                  else 'due ' || to_char(r.due_date, 'FMMon FMDD') end;
      perform bb_queue_push(r.id, r.shop, 'Hi ' || split_part(trim(r.name), ' ', 1) || ', your ' || bb_svc_phrase(r.service) || ' is ' || due
        || case when r.vehicle <> '' then ' for your ' || r.vehicle else '' end || '. Tap to book.', 'due-' || r.service);
    end if;
    update customer_due set pushed_at = now() where customer_id = r.id and service = r.service;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
  return n;
end $$;

create or replace function public.bb_reward_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare s shops; n int := 0; t reward_tiers;
begin
  if not exists (select 1 from push_subs where customer_id = new.id) then return new; end if;
  select * into s from shops where id = new.shop_id;
  if s.stamp_on and new.stamps >= s.stamp_goal and old.stamps < s.stamp_goal then
    n := n + bb_queue_push(new.id, s.name, bb_t(new.lang, 'Your next oil change is on us: ' || s.stamp_reward || '. Mention it at the counter!', '¡Su próximo cambio de aceite va por nuestra cuenta: ' || s.stamp_reward || '! Menciónelo en el mostrador.'), 'reward-stamps');
  end if;
  if new.points > old.points then
    select * into t from reward_tiers where shop_id = new.shop_id and points <= new.points and points > old.points order by points desc limit 1;
    if t.id is not null then
      n := n + bb_queue_push(new.id, s.name, bb_t(new.lang, 'You earned ' || t.title || '! Mention it on your next visit.', '¡Ganó ' || t.title || '! Menciónelo en su próxima visita.'), 'reward-points');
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
      perform bb_queue_push(r.cid, s.name, k.title || case when k.code <> '' then bb_t((select lang from customers where id = r.cid), ' · Code ', ' · Código ') || k.code else '' end || bb_t((select lang from customers where id = r.cid), '. Tap to see it on your card.', '. Toque para verlo en su tarjeta.'), 'offer-' || k.id);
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
      perform bb_queue_push(r.cid, s.name, k.title || case when k.code <> '' then bb_t((select lang from customers where id = r.cid), ' · Code ', ' · Código ') || k.code else '' end || bb_t((select lang from customers where id = r.cid), '. Tap to see it on your card.', '. Toque para verlo en su tarjeta.'), 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.cid and pushed_at is null;
    end if;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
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
      perform bb_queue_push(r.customer_id, s.name, k.title || case when k.code <> '' then bb_t((select lang from customers where id = r.customer_id), ' · Code ', ' · Código ') || k.code else '' end || bb_t((select lang from customers where id = r.customer_id), '. Tap to see it on your card.', '. Toque para verlo en su tarjeta.'), 'offer-' || k.id);
      update customer_offers set pushed_at = now() where campaign_id = k.id and customer_id = r.customer_id;
      pushes := pushes + 1;
    end loop;
    if pushes > 0 then perform bb_kick_push(); end if;
  end if;
  if k.by_email then mails := send_campaign_emails(250); end if;
  return json_build_object('id', k.id, 'recipients', n, 'pushed', pushes, 'emailed_now', mails);
end $$;

revoke execute on function public.set_card_lang(uuid,text) from public;
grant execute on function public.set_card_lang(uuid,text) to anon, authenticated;
revoke execute on function public.get_card(uuid) from public;
grant execute on function public.get_card(uuid) to anon, authenticated;
revoke execute on function public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean), public.run_auto_offers(), public.send_push_reminders(int) from public, anon, authenticated;
grant execute on function public.create_campaign(uuid,text,text,text,date,text,int,boolean,boolean) to authenticated;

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

-- BayBack update 015: Pro plan waiting list.
-- Shops leave their email on the homepage; each one is saved here and emailed to support@bayback.app.
-- Safe to run more than once.
create table if not exists public.pro_waitlist (
  id bigserial primary key,
  email text not null unique check (length(email) <= 120),
  shop_name text not null default '' check (length(shop_name) <= 80),
  created_at timestamptz not null default now()
);
alter table public.pro_waitlist enable row level security;
revoke all on public.pro_waitlist from anon, authenticated;

create or replace function public.join_pro_waitlist(p_email text, p_shop text default '') returns json
language plpgsql security definer set search_path = public as $$
declare e text := lower(trim(coalesce(p_email,''))); sh text := left(trim(coalesce(p_shop,'')), 80); new_id bigint; s shops;
begin
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(e) > 120 then raise exception 'bad_email'; end if;
  if (select count(*) from pro_waitlist where created_at > now() - interval '1 hour') >= 30 then raise exception 'too_many_tests'; end if;
  insert into pro_waitlist (email, shop_name) values (e, sh) on conflict (email) do nothing returning id into new_id;
  if new_id is not null then
    s.name := 'BayBack';
    perform bb_send(s, 'support@bayback.app', 'BayBack', 'Pro waiting list: ' || e,
      '<p><b>' || bb_html(e) || '</b>' || case when sh <> '' then ' (' || bb_html(sh) || ')' else '' end ||
      ' wants to hear when BayBack Pro is ready.</p><p>Total on the list: ' || (select count(*) from pro_waitlist) || '</p>', e);
  end if;
  return json_build_object('ok', true);
end $$;
revoke execute on function public.join_pro_waitlist(text, text) from public;
grant execute on function public.join_pro_waitlist(text, text) to anon, authenticated;

create or replace function public.admin_pro_waitlist() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_platform_admin() then raise exception 'admin_only'; end if;
  return (select coalesce(json_agg(w order by w.created_at desc), '[]'::json) from (select email, shop_name, created_at from pro_waitlist) w);
end $$;
revoke execute on function public.admin_pro_waitlist() from public, anon;
grant execute on function public.admin_pro_waitlist() to authenticated;

-- BayBack update 016: follow-up reminders, reminders for hand-entered dates, and a "Remind now" button.
-- Safe to run more than once.

-- How many days after the due date to remind again if the customer hasn't come in (0 = don't).
alter table public.shops add column if not exists remind_again1 int not null default 7  check (remind_again1 between 0 and 180);
alter table public.shops add column if not exists remind_again2 int not null default 30 check (remind_again2 between 0 and 180);
grant update (remind_again1, remind_again2) on public.shops to authenticated;

alter table public.customer_due add column if not exists note text not null default '' check (length(note) <= 120);
alter table public.customer_due add column if not exists nudges int not null default 0;
alter table public.customer_due add column if not exists nudged_at timestamptz;

-- A new due date starts the reminders over.
create or replace function public.bb_due_reset() returns trigger language plpgsql as $$
begin
  if new.due_date is distinct from old.due_date then new.nudges := 0; new.nudged_at := null; end if;
  return new;
end $$;
drop trigger if exists customer_due_reset on public.customer_due;
create trigger customer_due_reset before update on public.customer_due for each row execute function public.bb_due_reset();

-- Card shows the soonest due service; hand-entered ones ('Custom') show their note.
create or replace function public.bb_sync_next(p_customer uuid) returns void
language plpgsql security definer set search_path = public as $$
declare d record;
begin
  select due_date, service, note into d from customer_due where customer_id = p_customer order by due_date limit 1;
  if found then
    update customers set next_service_date = d.due_date, next_service_note = case when d.service = 'Custom' then d.note else d.service end where id = p_customer;
  else
    update customers set next_service_date = null, next_service_note = '' where id = p_customer;
  end if;
end $$;

-- Front desk "Next service": now gets automatic reminders too.
create or replace function public.set_next_service(p_customer uuid, p_date date, p_note text) returns public.customers
language plpgsql security definer set search_path = public as $$
declare c customers;
begin
  select * into c from customers where id = p_customer;
  if not found or not is_member(c.shop_id) then raise exception 'no_such_customer'; end if;
  if p_date is null then
    delete from customer_due where customer_id = c.id and service = 'Custom';
  else
    insert into customer_due (customer_id, shop_id, service, due_date, note)
    values (c.id, c.shop_id, 'Custom', p_date, left(trim(coalesce(p_note,'')), 120))
    on conflict (customer_id, service) do update set due_date = excluded.due_date, note = excluded.note, emailed_at = null, pushed_at = null;
  end if;
  perform bb_sync_next(c.id);
  select * into c from customers where id = p_customer;
  return c;
end $$;
revoke execute on function public.set_next_service(uuid, date, text) from public, anon;
grant execute on function public.set_next_service(uuid, date, text) to authenticated;

-- A visit takes care of a hand-entered date that was coming up or past.
create or replace function public.bb_visit_clears_custom() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'earn' then
    delete from customer_due where customer_id = new.customer_id and service = 'Custom' and due_date <= current_date + 14;
    if found then perform bb_sync_next(new.customer_id); end if;
  end if;
  return new;
end $$;
drop trigger if exists activity_clears_custom on public.activity;
create trigger activity_clears_custom after insert on public.activity for each row execute function public.bb_visit_clears_custom();

-- Dates typed in before this update start getting reminders.
insert into customer_due (customer_id, shop_id, service, due_date, note)
select c.id, c.shop_id, 'Custom', c.next_service_date, left(coalesce(c.next_service_note,''), 120)
from customers c
where c.next_service_date is not null and not exists (select 1 from customer_due d where d.customer_id = c.id)
on conflict do nothing;

-- Phone notification text for a due service.
create or replace function public.bb_due_push_text(p_name text, p_vehicle text, p_lang text, p_service text, p_due date) returns text
language sql stable as $$
  select case when p_lang = 'es' then
    'Hola ' || split_part(trim(p_name), ' ', 1) || ', '
      || case when p_vehicle <> '' then 'a su ' || p_vehicle || ' le toca ' else 'le toca su ' end || bb_svc_es(p_service)
      || ' (' || case when p_due < current_date then 'ya venció' when p_due = current_date then 'vence hoy' else 'vence el ' || bb_fecha(p_due) end || '). Toque para reservar.'
  else
    'Hi ' || split_part(trim(p_name), ' ', 1) || ', your ' || bb_svc_phrase(p_service) || ' is '
      || case when p_due < current_date then 'overdue' when p_due = current_date then 'due today' else 'due ' || to_char(p_due, 'FMMon FMDD') end
      || case when p_vehicle <> '' then ' for your ' || p_vehicle else '' end || '. Tap to book.'
  end
$$;

-- Send one reminder (email and/or notification) for one due row. Used by follow-ups and the "Remind now" button.
create or replace function public.bb_remind_one(p_customer uuid, p_service text) returns json
language plpgsql security definer set search_path = public as $$
declare c customers; s shops; d customer_due; msg text; e json; rid bigint; owner_email text; emailed boolean := false; pushed boolean := false;
begin
  select * into d from customer_due where customer_id = p_customer and service = p_service;
  select * into c from customers where id = p_customer;
  select * into s from shops where id = c.shop_id;
  if d.service = 'Custom' then msg := d.note;
  else select bb_pick(c.lang, message, message_es) into msg from service_rules where shop_id = s.id and service = d.service; end if;
  if c.emails_ok and c.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' and bb_email_room() > 0 then
    e := bb_service_email(s, c, d.service, d.due_date, coalesce(msg, ''));
    select email into owner_email from members where shop_id = s.id and role = 'owner' order by created_at limit 1;
    rid := bb_send(s, c.email, c.name, e->>'subject', e->>'html', owner_email);
    if rid is not null then
      emailed := true;
      insert into email_log (shop_id, customer_id, to_email, kind, request_id) values (s.id, c.id, c.email, 'reminder-again:' || d.service, rid);
    end if;
  end if;
  if exists (select 1 from push_subs p where p.customer_id = c.id) then
    perform bb_queue_push(c.id, s.name, bb_due_push_text(c.name, c.vehicle, c.lang, d.service, d.due_date), 'due-' || d.service);
    pushed := true;
  end if;
  update customer_due set nudged_at = now(),
    emailed_at = case when emailed then coalesce(emailed_at, now()) else emailed_at end,
    pushed_at  = case when pushed  then coalesce(pushed_at, now())  else pushed_at end
  where customer_id = p_customer and service = p_service;
  return json_build_object('emailed', emailed, 'pushed', pushed);
end $$;
revoke execute on function public.bb_remind_one(uuid, text) from public, anon, authenticated;

-- Each morning: remind again customers who still haven't come in.
create or replace function public.send_followups(p_limit int default 200) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; res json; anypush boolean := false;
begin
  for r in
    select d.customer_id, d.service
    from customer_due d
    join customers c on c.id = d.customer_id
    join shops s on s.id = d.shop_id
    left join service_rules sr on sr.shop_id = d.shop_id and sr.service = d.service
    where s.reminders_on and shop_active(s.id)
      and (sr.remind or d.service = 'Custom')
      and (d.emailed_at is not null or d.pushed_at is not null)
      and d.due_date < current_date and d.due_date >= current_date - 200
      and greatest(d.emailed_at, d.pushed_at, d.nudged_at) < now() - interval '3 days'
      and case d.nudges when 0 then s.remind_again1 > 0 and current_date >= d.due_date + s.remind_again1
                        when 1 then s.remind_again2 > 0 and current_date >= d.due_date + s.remind_again2
                        else false end
    order by d.due_date limit p_limit
  loop
    res := bb_remind_one(r.customer_id, r.service);
    update customer_due set nudges = nudges + 1 where customer_id = r.customer_id and service = r.service;
    if (res->>'pushed')::boolean then anypush := true; end if;
    n := n + 1;
  end loop;
  if anypush then perform bb_kick_push(); end if;
  return n;
end $$;
revoke execute on function public.send_followups(int) from public, anon, authenticated;

-- Front desk / dashboard "Remind now" button.
create or replace function public.remind_now(p_customer uuid) returns json
language plpgsql security definer set search_path = public as $$
declare c customers; d customer_due; res json;
begin
  select * into c from customers where id = p_customer;
  if not found or not is_member(c.shop_id) then raise exception 'no_such_customer'; end if;
  if not shop_active(c.shop_id) then raise exception 'subscription_inactive'; end if;
  select * into d from customer_due where customer_id = c.id order by due_date limit 1;
  if not found then raise exception 'no_due_service'; end if;
  if d.nudged_at > now() - interval '20 hours' then raise exception 'reminded_today'; end if;
  res := bb_remind_one(c.id, d.service);
  if (res->>'pushed')::boolean then perform bb_kick_push(); end if;
  return res;
end $$;
revoke execute on function public.remind_now(uuid) from public, anon;
grant execute on function public.remind_now(uuid) to authenticated;

create or replace function public.send_due_reminders(p_limit int default 250) returns int
language plpgsql security definer set search_path = public as $$
declare r record; e json; n int := 0; rid bigint; owner_email text;
begin
  for r in
    select c, s, d.service, d.due_date, case when d.service = 'Custom' then d.note else bb_pick(c.lang, sr.message, sr.message_es) end as message
    from customer_due d
    join customers c on c.id = d.customer_id
    join shops s on s.id = d.shop_id
    left join service_rules sr on sr.shop_id = d.shop_id and sr.service = d.service
    where s.reminders_on and shop_active(s.id) and (sr.remind or d.service = 'Custom')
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
  perform send_followups();
  return n;
end $$;
create or replace function public.send_push_reminders(p_limit int default 500) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; due text;
begin
  for r in
    select c.id, c.name, c.vehicle, c.lang, d.service, d.due_date, s.name as shop
    from customer_due d
    join customers c on c.id = d.customer_id
    join shops s on s.id = d.shop_id
    left join service_rules sr on sr.shop_id = d.shop_id and sr.service = d.service
    where s.reminders_on and shop_active(s.id) and (sr.remind or d.service = 'Custom')
      and exists (select 1 from push_subs p where p.customer_id = c.id)
      and d.due_date between current_date - 30 and current_date + 7
      and d.pushed_at is null
    order by d.due_date limit p_limit
  loop
    if r.lang = 'es' then
      due := case when r.due_date < current_date then 'ya venció' when r.due_date = current_date then 'vence hoy'
                  else 'vence el ' || bb_fecha(r.due_date) end;
      perform bb_queue_push(r.id, r.shop, 'Hola ' || split_part(trim(r.name), ' ', 1) || ', '
        || case when r.vehicle <> '' then 'a su ' || r.vehicle || ' le toca ' else 'le toca su ' end || bb_svc_es(r.service)
        || ' (' || due || '). Toque para reservar.', 'due-' || r.service);
    else
      due := case when r.due_date < current_date then 'overdue' when r.due_date = current_date then 'due today'
                  else 'due ' || to_char(r.due_date, 'FMMon FMDD') end;
      perform bb_queue_push(r.id, r.shop, 'Hi ' || split_part(trim(r.name), ' ', 1) || ', your ' || bb_svc_phrase(r.service) || ' is ' || due
        || case when r.vehicle <> '' then ' for your ' || r.vehicle else '' end || '. Tap to book.', 'due-' || r.service);
    end if;
    update customer_due set pushed_at = now() where customer_id = r.id and service = r.service;
    n := n + 1;
  end loop;
  if n > 0 then perform bb_kick_push(); end if;
  return n;
end $$;
-- BayBack update 017: "+14 days" adds to the trial's current end date instead of starting from today.
create or replace function public.admin_set_plan(p_shop uuid, p_plan text, p_status text, p_trial_days int default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_platform_admin() then raise exception 'admin_only'; end if;
  update shops set plan = p_plan, status = p_status,
    trial_ends_at = case when p_trial_days is null then trial_ends_at
                         else greatest(trial_ends_at, now()) + make_interval(days => p_trial_days) end
  where id = p_shop;
end $$;
