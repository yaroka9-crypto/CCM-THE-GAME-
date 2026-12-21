-- Creando Cuentos Maravillosos: salas en línea
-- Pegar TODO en Supabase > SQL Editor > New query > Run. Se puede correr más de una vez.

-- 1. Columnas que usa el juego (si ya existen, no las toca)
create table if not exists public.rooms (id bigint generated always as identity primary key);
create table if not exists public.players (id bigint generated always as identity primary key);

alter table public.rooms add column if not exists code text;
alter table public.rooms add column if not exists host_id uuid;
alter table public.rooms add column if not exists state jsonb;
alter table public.rooms add column if not exists version integer not null default 0;
alter table public.rooms add column if not exists created_at timestamptz not null default now();
alter table public.rooms add column if not exists updated_at timestamptz not null default now();

alter table public.players add column if not exists room_code text;
alter table public.players add column if not exists user_id uuid;
alter table public.players add column if not exists name text;
alter table public.players add column if not exists created_at timestamptz not null default now();

-- Otras columnas obligatorias que el juego no llena pasan a ser opcionales
do $$
declare c record;
begin
  for c in
    select table_name, column_name from information_schema.columns col
    where table_schema = 'public' and table_name in ('rooms','players')
      and is_nullable = 'NO' and column_default is null and is_identity = 'NO'
      and column_name not in ('code','version','created_at','updated_at')
      and not exists (
        select 1 from information_schema.key_column_usage k
        join information_schema.table_constraints t on t.constraint_name = k.constraint_name and t.table_schema = k.table_schema
        where t.constraint_type = 'PRIMARY KEY' and k.table_schema = 'public'
          and k.table_name = col.table_name and k.column_name = col.column_name)
  loop
    execute format('alter table public.%I alter column %I drop not null', c.table_name, c.column_name);
  end loop;
end $$;

-- 2. Un código por sala, un lugar por persona en cada sala
create unique index if not exists rooms_code_key on public.rooms (code);
create unique index if not exists players_room_user_key on public.players (room_code, user_id);
do $$ begin
  alter table public.players add constraint players_room_code_fkey
    foreign key (room_code) references public.rooms (code) on delete cascade not valid;
exception when duplicate_object then null; end $$;

-- 3. Seguridad (RLS): solo quien está en la sala la ve y la cambia
create or replace function public.ccm_is_member(rc text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.players where room_code = rc and user_id = auth.uid());
$$;

alter table public.rooms enable row level security;
alter table public.players enable row level security;

do $$ declare p record; begin
  for p in select policyname, tablename from pg_policies where schemaname = 'public' and tablename in ('rooms','players') loop
    execute format('drop policy %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;

create policy rooms_read on public.rooms for select to authenticated
  using (host_id = auth.uid() or public.ccm_is_member(code));
create policy rooms_create on public.rooms for insert to authenticated
  with check (host_id = auth.uid());
create policy rooms_play on public.rooms for update to authenticated
  using (public.ccm_is_member(code)) with check (public.ccm_is_member(code));

-- user_id = auth.uid(): quien entra a una sala debe poder ver su propia fila al crearla
-- (sin esto, unirse falla con "new row violates row-level security policy")
create policy players_read on public.players for select to authenticated
  using (user_id = auth.uid() or public.ccm_is_member(room_code));
create policy players_join on public.players for insert to authenticated
  with check (user_id = auth.uid());
create policy players_rename on public.players for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy players_leave on public.players for delete to authenticated
  using (user_id = auth.uid());

-- 3b. Permisos de tabla: sin esto Supabase responde "permission denied for table rooms"
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on public.rooms, public.players to authenticated;
grant usage, select on all sequences in schema public to authenticated;
grant execute on function public.ccm_is_member(text) to authenticated;

-- 4. Tiempo real
do $$ begin alter publication supabase_realtime add table public.rooms;
exception when duplicate_object then null; end $$;
do $$ begin alter publication supabase_realtime add table public.players;
exception when duplicate_object then null; end $$;

-- 5. Limpieza: borra salas sin movimiento hace más de 7 días (correr cuando quieras)
-- delete from public.rooms where updated_at < now() - interval '7 days';
