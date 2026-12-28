-- BayBack update 012: add the founding plan ($39/month for the first shops).
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.shops'::regclass and contype = 'c'
           and pg_get_constraintdef(oid) like '%plan%' and pg_get_constraintdef(oid) like '%starter%' loop
    execute format('alter table public.shops drop constraint %I', c);
  end loop;
end $$;
alter table public.shops add constraint shops_plan_check check (plan in ('trial','founding','starter','pro','comp'));
