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
