-- Platd shopping list. Run once in Supabase: SQL Editor > New query > paste > Run.
create table shopping (
  user_id uuid primary key default auth.uid() references auth.users on delete cascade,
  items jsonb not null default '[]',
  updated_at timestamptz not null default now()
);
alter table shopping enable row level security;
create policy "my shopping list" on shopping for all using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update, delete on shopping to authenticated;
