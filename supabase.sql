-- Nous Deux : base de données Supabase
-- À coller une seule fois dans Supabase > SQL Editor > New query > Run.
-- Personne n'accède directement aux tables : tout passe par les fonctions ci-dessous,
-- qui vérifient le couple de la personne connectée et cachent les réponses secrètes.

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.couples(
  id uuid primary key default gen_random_uuid(),
  code text unique not null,
  created_at timestamptz default now());

create table if not exists public.profiles(
  couple_id uuid references public.couples on delete cascade,
  slot smallint check (slot in (0,1)),
  name text not null,
  pin_hash text not null,
  primary key(couple_id, slot));

create table if not exists public.members(
  user_id uuid primary key references auth.users on delete cascade,
  couple_id uuid not null references public.couples on delete cascade,
  slot smallint not null,
  created_at timestamptz default now());

create table if not exists public.items(
  couple_id uuid references public.couples on delete cascade,
  k text,
  v jsonb,
  deleted boolean not null default false,
  updated_at timestamptz not null default clock_timestamp(),
  primary key(couple_id, k));
create index if not exists items_sync on public.items(couple_id, updated_at);

create table if not exists public.attempts(code text, at timestamptz default now());
create index if not exists attempts_code on public.attempts(code, at);

alter table public.couples enable row level security;
alter table public.profiles enable row level security;
alter table public.members enable row level security;
alter table public.items enable row level security;
alter table public.attempts enable row level security;
-- (aucune policy : les tables sont fermées, seules les fonctions y accèdent)

-- Créer un couple : la personne devient le partenaire 1
create or replace function public.create_couple(p_name text, p_pin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare c uuid; cd text;
  w text[] := array['LUNE','SOLEIL','ETOILE','COEUR','NUAGE','PLAGE','FLEUR','BISOU','CIEL','OCEAN','MIEL','AURORE','CERISE','PERLE','ORAGE','SUCRE'];
begin
  if auth.uid() is null then raise exception 'auth'; end if;
  if p_pin !~ '^[0-9]{4}$' then raise exception 'pin'; end if;
  if length(trim(p_name)) not between 1 and 20 then raise exception 'name'; end if;
  loop
    cd := w[1 + floor(random() * array_length(w, 1))::int] || '-' || lpad(floor(random() * 10000)::int::text, 4, '0');
    exit when not exists (select 1 from couples where code = cd);
  end loop;
  insert into couples(code) values (cd) returning id into c;
  insert into profiles values (c, 0, trim(p_name), crypt(p_pin, gen_salt('bf')));
  insert into members(user_id, couple_id, slot) values (auth.uid(), c, 0)
    on conflict (user_id) do update set couple_id = excluded.couple_id, slot = excluded.slot;
  return json_build_object('code', cd, 'slot', 0);
end $$;

-- Rejoindre un couple (place libre) ou se reconnecter (prénom + code secret)
create or replace function public.join_couple(p_code text, p_name text, p_pin text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare c uuid; s smallint; cd text := upper(trim(p_code)); n text := lower(trim(p_name));
begin
  if auth.uid() is null then raise exception 'auth'; end if;
  if (select count(*) from attempts where code = cd and at > now() - interval '15 minutes') >= 8 then raise exception 'trop_essais'; end if;
  select id into c from couples where code = cd;
  if c is null then insert into attempts(code) values (cd); raise exception 'code_inconnu'; end if;
  if p_pin !~ '^[0-9]{4}$' then raise exception 'pin'; end if;
  if length(trim(p_name)) not between 1 and 20 then raise exception 'name'; end if;
  select slot into s from profiles where couple_id = c and lower(name) = n and pin_hash = crypt(p_pin, pin_hash);
  if s is null then
    if exists (select 1 from profiles where couple_id = c and lower(name) = n)
       or exists (select 1 from profiles where couple_id = c and slot = 1) then
      insert into attempts(code) values (cd); raise exception 'mauvais_code_secret';
    end if;
    insert into profiles values (c, 1, trim(p_name), crypt(p_pin, gen_salt('bf')));
    s := 1;
  end if;
  insert into members(user_id, couple_id, slot) values (auth.uid(), c, s)
    on conflict (user_id) do update set couple_id = excluded.couple_id, slot = excluded.slot;
  return json_build_object('code', cd, 'slot', s);
end $$;

-- Mon couple : code, ma place, les deux prénoms
create or replace function public.my_couple()
returns json language sql security definer set search_path = public stable as $$
  select json_build_object('cid', m.couple_id, 'code', c.code, 'slot', m.slot,
    'names', json_build_array(
      (select name from profiles where couple_id = m.couple_id and slot = 0),
      (select name from profiles where couple_id = m.couple_id and slot = 1)))
  from members m join couples c on c.id = m.couple_id where m.user_id = auth.uid();
$$;

create or replace function public.rename_me(p_name text)
returns boolean language plpgsql security definer set search_path = public as $$
declare m members;
begin
  select * into m from members where user_id = auth.uid();
  if not found or length(trim(p_name)) not between 1 and 20 then return false; end if;
  update profiles set name = trim(p_name) where couple_id = m.couple_id and slot = m.slot;
  return true;
end $$;

-- Lire les données du couple, en cachant ce que l'autre ne doit pas encore voir
create or replace function public.get_items(p_since timestamptz)
returns jsonb language plpgsql security definer set search_path = public stable as $$
declare m members; u int; o int; r record; val jsonb; mine jsonb;
  t timestamptz := clock_timestamp(); res jsonb := '[]'; dels jsonb := '[]';
begin
  select * into m from members where user_id = auth.uid();
  if not found then raise exception 'no_couple'; end if;
  u := m.slot; o := 1 - u;
  for r in select it.k, it.v, it.deleted from items it
           where it.couple_id = m.couple_id
             and (p_since is null or it.updated_at > p_since or it.k like 'ev:%' or it.k like 'ck:%') loop
    if r.deleted then dels := dels || to_jsonb(r.k); continue; end if;
    val := r.v;
    if r.k = 'ev:' || o then
      select it.v into mine from items it where it.couple_id = m.couple_id and it.k = 'ev:' || u and not it.deleted;
      if mine is null then
        val := (select coalesce(jsonb_agg(0), '[]') from jsonb_array_elements(r.v));
      else
        val := (select coalesce(jsonb_agg(
                 case when coalesce((mine ->> (e.i - 1)::int)::int, 0) > 0 and coalesce((e.x #>> '{}')::int, 0) > 0
                      then e.x else '0'::jsonb end order by e.i), '[]')
                from jsonb_array_elements(r.v) with ordinality e(x, i));
      end if;
    elsif r.k like 'ck:%:' || o then
      if not exists (select 1 from items it where it.couple_id = m.couple_id
                     and it.k = left(r.k, length(r.k) - 1) || u and not it.deleted) then
        val := '{"hidden":true}';
      end if;
    elsif r.k like 'a:hotLog/%' or r.k like 'a:souvenirs/%' or r.k like 'a:paints/%' then
      declare f text := case when r.k like 'a:hotLog/%' then 'a' when r.k like 'a:paints/%' then 'img' else 'e' end;
      begin
        if coalesce(val -> f -> u, 'null'::jsonb) = 'null'::jsonb
           and coalesce(val -> f -> o, 'null'::jsonb) <> 'null'::jsonb then
          val := jsonb_set(val, array[f, o::text], '{"hidden":true}');
        end if;
      end;
    elsif r.k like 'a:draws/%' then
      if coalesce((val ->> 'by')::int, -1) <> u and coalesce(val -> 'guess', 'null'::jsonb) = 'null'::jsonb then
        val := (val - 'word') || '{"masked":true}';
      end if;
    elsif r.k like 'a:duels/%' then
      if jsonb_typeof(val -> 'a' -> o) = 'array' then
        val := jsonb_set(val, array['a', o::text], (select coalesce(jsonb_agg(
                 case when coalesce(val -> 'a' -> u -> (e.i - 1)::int, 'null'::jsonb) = 'null'::jsonb
                           and e.x <> 'null'::jsonb then '{"h":1}'::jsonb else e.x end order by e.i), '[]')
                 from jsonb_array_elements(val -> 'a' -> o) with ordinality e(x, i)));
      end if;
    elsif r.k like 'l:cadeaux/%' then
      if (val ->> 'for')::int = u then continue; end if;
    elsif r.k like 'a:capsules/%' then
      if coalesce((val ->> 'to')::int, -1) in (u, 2) and coalesce((val ->> 'from')::int, -1) <> u
         and not coalesce((val ->> 'opened')::boolean, false)
         and (val ->> 'mode' <> 'date' or (val ->> 'date')::date > (now() at time zone 'Europe/Paris')::date) then
        val := (val - 'msg' - 'vid') || '{"msg":"","masked":true}';
      end if;
    end if;
    res := res || jsonb_build_object('k', r.k, 'v', val);
  end loop;
  return jsonb_build_object('now', t - interval '5 seconds', 'items', res, 'deleted', dels);
end $$;

-- Écrire : chacun ne peut écrire que ses propres réponses secrètes
create or replace function public.put_items(p_set jsonb, p_del text[])
returns boolean language plpgsql security definer set search_path = public as $$
declare m members; u int; o int; kv record; st jsonb; nv jsonb;
begin
  select * into m from members where user_id = auth.uid();
  if not found then raise exception 'no_couple'; end if;
  if octet_length(coalesce(p_set, '{}')::text) > 4000000 then raise exception 'trop_gros'; end if;
  u := m.slot; o := 1 - u;
  for kv in select key, value from jsonb_each(coalesce(p_set, '{}')) loop
    continue when kv.key !~ '^(a|l|o|w|ck|ev):' or length(kv.key) > 120;
    continue when kv.key = 'ev:' || o or kv.key like 'ck:%:' || o or kv.key = 'w:' || o;
    nv := kv.value;
    select it.v into st from items it where it.couple_id = m.couple_id and it.k = kv.key and not it.deleted;
    if st is not null then
      if (kv.key like 'a:hotLog/%' or kv.key like 'a:souvenirs/%' or kv.key like 'a:paints/%')
         and coalesce(st -> (case when kv.key like 'a:hotLog/%' then 'a' when kv.key like 'a:paints/%' then 'img' else 'e' end) -> o, 'null'::jsonb) <> 'null'::jsonb
         and coalesce(nv -> (case when kv.key like 'a:hotLog/%' then 'a' when kv.key like 'a:paints/%' then 'img' else 'e' end) -> o, 'null'::jsonb) in ('null'::jsonb, '{"hidden":true}'::jsonb) then
        nv := jsonb_set(nv, array[case when kv.key like 'a:hotLog/%' then 'a' when kv.key like 'a:paints/%' then 'img' else 'e' end, o::text],
                        st -> (case when kv.key like 'a:hotLog/%' then 'a' when kv.key like 'a:paints/%' then 'img' else 'e' end) -> o);
      elsif kv.key like 'a:capsules/%' and nv ? 'masked' then
        nv := st;
      elsif kv.key like 'a:draws/%' then
        if coalesce((st ->> 'by')::int, -1) = u then
          nv := nv || jsonb_build_object('guess', coalesce(st -> 'guess', 'null'::jsonb));
        else
          nv := st || jsonb_build_object('guess', coalesce(nv -> 'guess', 'null'::jsonb));
        end if;
      elsif kv.key like 'a:duels/%' and jsonb_typeof(nv -> 'a') = 'array' then
        nv := jsonb_set(nv, array['a', o::text], coalesce(st -> 'a' -> o, '[]'::jsonb));
      end if;
    end if;
    insert into items(couple_id, k, v, deleted, updated_at)
      values (m.couple_id, kv.key, nv, false, clock_timestamp())
      on conflict (couple_id, k) do update set v = excluded.v, deleted = false, updated_at = clock_timestamp();
  end loop;
  update items set deleted = true, v = null, updated_at = clock_timestamp()
    where couple_id = m.couple_id and k = any(coalesce(p_del, '{}')) and k ~ '^(a|l|ev|ck|w):'
      and k <> 'ev:' || o and k <> 'w:' || o and k not like 'ck:%:' || o;
  return true;
end $$;

-- Ouvrir une capsule quand c'est le moment
create or replace function public.open_capsule(p_id text)
returns boolean language plpgsql security definer set search_path = public as $$
declare m members;
begin
  select * into m from members where user_id = auth.uid();
  if not found then return false; end if;
  update items set v = jsonb_set(v, '{opened}', 'true'), updated_at = clock_timestamp()
   where couple_id = m.couple_id and k = 'a:capsules/' || p_id and not deleted
     and coalesce((v ->> 'to')::int, -1) in (m.slot, 2)
     and (v ->> 'mode' <> 'date' or (v ->> 'date')::date <= (now() at time zone 'Europe/Paris')::date);
  return found;
end $$;

-- Tout effacer pour le couple
create or replace function public.wipe_couple()
returns boolean language plpgsql security definer set search_path = public as $$
declare m members;
begin
  select * into m from members where user_id = auth.uid();
  if not found then return false; end if;
  update items set deleted = true, v = null, updated_at = clock_timestamp() where couple_id = m.couple_id;
  return true;
end $$;

revoke all on function public.create_couple, public.join_couple, public.my_couple, public.rename_me,
  public.get_items, public.put_items, public.open_capsule, public.wipe_couple from public, anon;
grant execute on function public.create_couple, public.join_couple, public.my_couple, public.rename_me,
  public.get_items, public.put_items, public.open_capsule, public.wipe_couple to authenticated;

-- Vidéos des capsules : dossier privé par couple (50 Mo max par vidéo)
insert into storage.buckets (id, name, public, file_size_limit)
values ('videos', 'videos', false, 52428800) on conflict (id) do nothing;

drop policy if exists "nous deux videos" on storage.objects;
create policy "nous deux videos" on storage.objects for all to authenticated
  using (bucket_id = 'videos' and (storage.foldername(name))[1] = (select couple_id::text from public.members where user_id = auth.uid()))
  with check (bucket_id = 'videos' and (storage.foldername(name))[1] = (select couple_id::text from public.members where user_id = auth.uid()));
