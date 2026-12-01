-- Nous Deux : notifications (à exécuter une fois, après supabase.sql)
create table if not exists public.push_config(id int primary key, public_key text not null, private_key text not null);
create table if not exists public.push_subs(
  endpoint text primary key,
  sub jsonb not null,
  user_id uuid not null references auth.users on delete cascade,
  couple_id uuid not null references public.couples on delete cascade,
  slot smallint not null,
  created_at timestamptz default now());
create index if not exists push_subs_couple on public.push_subs(couple_id, slot);
create table if not exists public.push_log(user_id uuid, kind text, at timestamptz default now());
create index if not exists push_log_user on public.push_log(user_id, kind, at);
alter table public.push_config enable row level security;
alter table public.push_subs enable row level security;
alter table public.push_log enable row level security;
-- seule la fonction serveur (service_role) y touche
grant select, insert, update, delete on public.push_config, public.push_subs, public.push_log to service_role;
grant select on public.members, public.profiles to service_role;
