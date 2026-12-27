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
