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
