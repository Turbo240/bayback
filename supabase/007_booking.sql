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
