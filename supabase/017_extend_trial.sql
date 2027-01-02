-- BayBack update 017: "+14 days" adds to the trial's current end date instead of starting from today.
create or replace function public.admin_set_plan(p_shop uuid, p_plan text, p_status text, p_trial_days int default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_platform_admin() then raise exception 'admin_only'; end if;
  update shops set plan = p_plan, status = p_status,
    trial_ends_at = case when p_trial_days is null then trial_ends_at
                         else greatest(trial_ends_at, now()) + make_interval(days => p_trial_days) end
  where id = p_shop;
end $$;
