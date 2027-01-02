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