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
