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
