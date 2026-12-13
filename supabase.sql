-- Run once in Supabase: SQL Editor > New query > paste > Run
create table recipes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  data jsonb not null,
  is_public boolean not null default false,
  created_at timestamptz not null default now()
);
alter table recipes enable row level security;
create policy "own recipes" on recipes for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "shared recipes are readable" on recipes for select using (is_public);
