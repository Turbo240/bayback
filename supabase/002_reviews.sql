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
