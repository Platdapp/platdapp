-- Platd Social, phase 1 part 2. Run once in Supabase: SQL Editor > New query > paste > Run.
-- Follower and following lists (public accounts only, private followers stay hidden from strangers)
create policy "see public follow edges" on follows for select
  using (status = 'accepted' and can_view_author(followee_id) and can_view_author(follower_id));

-- Blocking: stores the block and removes any follow in either direction
create function block_user(target uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if target = auth.uid() then raise exception 'You cannot block yourself'; end if;
  insert into blocks (blocker_id, blocked_id) values (auth.uid(), target) on conflict do nothing;
  delete from follows where (follower_id = auth.uid() and followee_id = target) or (follower_id = target and followee_id = auth.uid());
end $$;
grant execute on function block_user(uuid) to authenticated;

-- Shareable links: logged-out visitors can read profiles and PUBLIC posts of PUBLIC accounts (the existing rules still apply)
grant select on profiles, posts to anon;
