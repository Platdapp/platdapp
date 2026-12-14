-- Platd Social, phase 1. Run once in Supabase: SQL Editor > New query > paste > Run.
-- Adds new tables only. The one change to existing access: the open "shared recipes are readable"
-- policy on recipes is replaced by a function that returns ONE shared recipe by its id (no listing).

create table profiles (
  id uuid primary key references auth.users on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_]{3,20}$'),
  display_name text not null default '',
  bio text not null default '' check (char_length(bio) <= 200),
  avatar_url text,
  is_private boolean not null default false,
  followers_count int not null default 0,
  following_count int not null default 0,
  posts_count int not null default 0,
  created_at timestamptz not null default now()
);
create table follows (
  follower_id uuid not null references profiles(id) on delete cascade,
  followee_id uuid not null references profiles(id) on delete cascade,
  status text not null default 'accepted' check (status in ('accepted','pending')),
  created_at timestamptz not null default now(),
  primary key (follower_id, followee_id),
  check (follower_id <> followee_id)
);
create index on follows (followee_id, status);
create table blocks (
  blocker_id uuid not null references profiles(id) on delete cascade,
  blocked_id uuid not null references profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);
create table posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references profiles(id) on delete cascade,
  recipe_id uuid references recipes(id) on delete set null,
  recipe jsonb not null,
  caption text not null default '' check (char_length(caption) <= 500),
  cover_url text,
  hashtags text[] not null default '{}' check (cardinality(hashtags) <= 5),
  category text not null default 'other',
  visibility text not null default 'public' check (visibility in ('public','followers')),
  like_count int not null default 0,
  repost_count int not null default 0,
  created_at timestamptz not null default now()
);
create unique index on posts (recipe_id) where recipe_id is not null;
create index on posts (created_at desc);
create index on posts (author_id, created_at desc);
create index on posts using gin (hashtags);
create table likes (post_id uuid not null references posts(id) on delete cascade, user_id uuid not null default auth.uid() references profiles(id) on delete cascade, created_at timestamptz not null default now(), primary key (post_id, user_id));
create table favorites (post_id uuid not null references posts(id) on delete cascade, user_id uuid not null default auth.uid() references profiles(id) on delete cascade, created_at timestamptz not null default now(), primary key (post_id, user_id));
create table reposts (post_id uuid not null references posts(id) on delete cascade, user_id uuid not null default auth.uid() references profiles(id) on delete cascade, created_at timestamptz not null default now(), primary key (post_id, user_id));

-- helpers (security definer so policies can look across tables without recursion)
create function is_following(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists (select 1 from follows where follower_id = a and followee_id = b and status = 'accepted') $$;
create function is_blocked_pair(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists (select 1 from blocks where (blocker_id = a and blocked_id = b) or (blocker_id = b and blocked_id = a)) $$;
create function can_view_author(author uuid) returns boolean language sql stable security definer set search_path = public as
$$ select coalesce(auth.uid() = author, false) or (
     not is_blocked_pair(auth.uid(), author)
     and (is_following(auth.uid(), author) or not coalesce((select is_private from profiles where id = author), false))) $$;

-- follows: private accounts turn a follow into a pending request; blocked pairs can't follow
create function follows_before() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if is_blocked_pair(new.follower_id, new.followee_id) then raise exception 'You cannot follow this account'; end if;
  new.status := case when (select is_private from profiles where id = new.followee_id) then 'pending' else 'accepted' end;
  return new;
end $$;
create trigger follows_before_ins before insert on follows for each row execute function follows_before();
create function follows_counter() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (tg_op = 'INSERT' and new.status = 'accepted') or (tg_op = 'UPDATE' and old.status = 'pending' and new.status = 'accepted') then
    update profiles set followers_count = followers_count + 1 where id = new.followee_id;
    update profiles set following_count = following_count + 1 where id = new.follower_id;
  elsif tg_op = 'DELETE' and old.status = 'accepted' then
    update profiles set followers_count = greatest(followers_count - 1, 0) where id = old.followee_id;
    update profiles set following_count = greatest(following_count - 1, 0) where id = old.follower_id;
  end if;
  return null;
end $$;
create trigger follows_counter_t after insert or update or delete on follows for each row execute function follows_counter();
create function respond_follow(follower uuid, approve boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if approve then update follows set status = 'accepted' where follower_id = follower and followee_id = auth.uid() and status = 'pending';
  else delete from follows where follower_id = follower and followee_id = auth.uid() and status = 'pending'; end if;
end $$;

create function posts_counter() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then update profiles set posts_count = posts_count + 1 where id = new.author_id;
  else update profiles set posts_count = greatest(posts_count - 1, 0) where id = old.author_id; end if;
  return null;
end $$;
create trigger posts_counter_t after insert or delete on posts for each row execute function posts_counter();
create function reaction_counter() returns trigger language plpgsql security definer set search_path = public as $$
declare d int := case when tg_op = 'INSERT' then 1 else -1 end; pid uuid := coalesce(new.post_id, old.post_id);
begin
  if tg_argv[0] = 'like_count' then update posts set like_count = greatest(like_count + d, 0) where id = pid;
  else update posts set repost_count = greatest(repost_count + d, 0) where id = pid; end if;
  return null;
end $$;
create trigger likes_counter after insert or delete on likes for each row execute function reaction_counter('like_count');
create trigger reposts_counter after insert or delete on reposts for each row execute function reaction_counter('repost_count');

-- row level security
alter table profiles enable row level security;
alter table follows enable row level security;
alter table blocks enable row level security;
alter table posts enable row level security;
alter table likes enable row level security;
alter table favorites enable row level security;
alter table reposts enable row level security;

create policy "profiles are public" on profiles for select using (true);
create policy "create own profile" on profiles for insert with check (id = auth.uid());
create policy "edit own profile" on profiles for update using (id = auth.uid()) with check (id = auth.uid());

create policy "see my follow rows" on follows for select using (follower_id = auth.uid() or followee_id = auth.uid());
create policy "follow" on follows for insert with check (follower_id = auth.uid());
create policy "unfollow or remove follower" on follows for delete using (follower_id = auth.uid() or followee_id = auth.uid());

create policy "my blocks" on blocks for all using (blocker_id = auth.uid()) with check (blocker_id = auth.uid());

create policy "see allowed posts" on posts for select using (
  author_id = auth.uid() or (can_view_author(author_id) and (visibility = 'public' or is_following(auth.uid(), author_id))));
create policy "publish own" on posts for insert with check (author_id = auth.uid()
  and (recipe_id is null or exists (select 1 from recipes r where r.id = recipe_id and r.user_id = auth.uid())));
create policy "edit own post" on posts for update using (author_id = auth.uid()) with check (author_id = auth.uid());
create policy "delete own post" on posts for delete using (author_id = auth.uid());

create policy "my likes" on likes for select using (user_id = auth.uid());
create policy "like visible posts" on likes for insert with check (user_id = auth.uid() and exists (select 1 from posts p where p.id = post_id));
create policy "unlike" on likes for delete using (user_id = auth.uid());
create policy "my favorites" on favorites for select using (user_id = auth.uid());
create policy "favorite visible posts" on favorites for insert with check (user_id = auth.uid() and exists (select 1 from posts p where p.id = post_id));
create policy "unfavorite" on favorites for delete using (user_id = auth.uid());
create policy "see allowed reposts" on reposts for select using (user_id = auth.uid() or (can_view_author(user_id) and exists (select 1 from posts p where p.id = post_id)));
create policy "repost public posts" on reposts for insert with check (user_id = auth.uid()
  and exists (select 1 from posts p where p.id = post_id and p.visibility = 'public' and p.author_id <> auth.uid()));
create policy "remove my repost" on reposts for delete using (user_id = auth.uid());

-- grants (column-level, so counters and ids can't be forged from the browser)
grant usage on schema public to anon, authenticated;
grant select on profiles, posts, follows, blocks, likes, favorites, reposts to authenticated;
grant insert (id, username, display_name) on profiles to authenticated;
grant update (display_name, bio, avatar_url, is_private) on profiles to authenticated;
grant insert (author_id, recipe_id, recipe, caption, cover_url, hashtags, category, visibility) on posts to authenticated;
grant update (recipe, caption, cover_url, hashtags, category, visibility) on posts to authenticated;
grant delete on posts to authenticated;
grant insert (follower_id, followee_id) on follows to authenticated;
grant delete on follows to authenticated;
grant select, insert, delete on blocks, likes, favorites, reposts to authenticated;
grant execute on function is_following(uuid, uuid), is_blocked_pair(uuid, uuid), can_view_author(uuid), respond_follow(uuid, boolean) to authenticated;
grant execute on function is_following(uuid, uuid), is_blocked_pair(uuid, uuid), can_view_author(uuid) to anon;

-- shared recipe links: one recipe by id, no listing
drop policy "shared recipes are readable" on recipes;
create function get_shared_recipe(rid uuid) returns jsonb language sql stable security definer set search_path = public as
$$ select to_jsonb(r) from recipes r where r.id = rid and r.is_public $$;
grant execute on function get_shared_recipe(uuid) to anon, authenticated;

-- photo storage (covers and avatars): resized by the app, 2 MB cap, own folder only
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('covers', 'covers', true, 2097152, array['image/jpeg','image/png','image/webp']),
  ('avatars', 'avatars', true, 2097152, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;
create policy "upload own images" on storage.objects for insert to authenticated
  with check (bucket_id in ('covers','avatars') and (storage.foldername(name))[1] = auth.uid()::text);
create policy "delete own images" on storage.objects for delete to authenticated
  using (bucket_id in ('covers','avatars') and (storage.foldername(name))[1] = auth.uid()::text);
