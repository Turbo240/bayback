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
