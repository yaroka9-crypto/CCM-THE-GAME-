-- Creando Cuentos Maravillosos: La Plenaria (archivo público de cuentos)
-- Correr DESPUÉS de supabase-salas.sql.
-- Pegar TODO en Supabase > SQL Editor > New query > Run. Se puede correr más de una vez: no borra cuentos ni cambia la clave.
-- Al final muestra la CLAVE DE CUIDADO: guárdala, sirve para quitar cualquier cuento. No la publiques.

-- 1. Los cuentos
create table if not exists public.plenaria (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  title text not null,
  signature text,                         -- null = anónimo
  place text,
  lang text not null default 'es',
  cards text[] not null,
  sparks text[] not null,
  body text not null,
  retold boolean not null default false,  -- cuento recontado en la mesa
  hidden boolean not null default false,  -- quitado por quien cuida la Plenaria
  user_id uuid not null,                  -- quién lo envió (no es público)
  room_code text not null,                -- de qué mesa salió (no es público)
  game_id text not null,
  unique (room_code, game_id)             -- cada partida manda un solo cuento
);

create table if not exists public.plenaria_clave (
  uno boolean primary key default true check (uno),
  clave text not null default substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)
);
insert into public.plenaria_clave default values on conflict do nothing;

-- 2. Seguridad: el público solo lee, y solo las columnas públicas. Escribir y quitar pasa por las funciones de abajo.
alter table public.plenaria enable row level security;
alter table public.plenaria_clave enable row level security;
revoke all on public.plenaria, public.plenaria_clave from public, anon, authenticated;
drop policy if exists plenaria_read on public.plenaria;
create policy plenaria_read on public.plenaria for select to anon, authenticated using (not hidden);
grant usage on schema public to anon, authenticated;
grant select (id, created_at, title, signature, place, lang, cards, sparks, body, retold, hidden) on public.plenaria to anon, authenticated;

-- 3. Enviar: el texto sale de la mesa misma, y solo quien ganó la votación puede enviarlo
create or replace function public.ccm_enviar_cuento(p_code text, p_title text, p_signature text, p_place text, p_cards text[], p_minor boolean)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  st jsonb; win text; seat int; teller jsonb; src jsonb; story text; v_id bigint;
begin
  if auth.uid() is null then raise exception 'ccm_sin_sesion'; end if;
  select state into st from public.rooms where code = p_code;
  win := st->>'winner';
  if st is null or st->>'phase' <> 'end' or coalesce(st->>'gid', '') = '' or win is null or win !~ '^[or][0-9]$' then
    raise exception 'ccm_sin_ganador';
  end if;
  seat := substr(win, 2)::int;
  teller := st->'players'->seat;
  -- quien contó el cuento; si es una voz de Claude, quien abrió la sala
  if coalesce(teller->>'uid', st->>'host') is distinct from auth.uid()::text then raise exception 'ccm_no_es_tuyo'; end if;
  if left(win, 1) = 'o' then
    src := teller;
    select string_agg(x.p->>'text', E'\n\n' order by x.n) into story
      from jsonb_array_elements(teller->'parts') with ordinality as x(p, n);
  else
    src := st->'players'->((teller->>'retellOf')::int);
    story := teller->>'retell';
  end if;
  if coalesce(btrim(p_title), '') = '' then raise exception 'ccm_sin_titulo'; end if;
  if coalesce(btrim(story), '') = '' or length(story) > 40000 then raise exception 'ccm_cuento_invalido'; end if;
  if cardinality(p_cards) is distinct from 3 or exists (select 1 from unnest(p_cards) c where c is null or length(c) > 60) then
    raise exception 'ccm_cartas_invalidas';
  end if;
  if (select count(*) from public.plenaria where user_id = auth.uid() and created_at > now() - interval '1 day') >= 20 then
    raise exception 'ccm_muchos';
  end if;
  insert into public.plenaria (title, signature, place, lang, cards, sparks, body, retold, user_id, room_code, game_id)
  values (left(btrim(p_title), 80), nullif(left(btrim(p_signature), 40), ''),
          case when coalesce(p_minor, true) then null else nullif(left(btrim(p_place), 60), '') end,
          case when st->>'lang' in ('en', 'pt') then st->>'lang' else 'es' end, p_cards,
          array(select left(s, 60) from jsonb_array_elements_text(src->'chispas') s limit 2),
          story, left(win, 1) = 'r', auth.uid(), p_code, left(st->>'gid', 40))
  on conflict (room_code, game_id) do nothing returning id into v_id;
  if v_id is null then raise exception 'ccm_ya_enviado'; end if;
  return v_id;
end $$;

-- 4. Quitar: quien lo envió lo borra; quien tiene la clave lo esconde (en la tabla se puede volver a mostrar: hidden = false)
create or replace function public.ccm_mis_cuentos() returns setof bigint
language sql stable security definer set search_path = '' as $$
  select id from public.plenaria where user_id = auth.uid();
$$;

create or replace function public.ccm_quitar_cuento(p_id bigint, p_clave text default null) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.plenaria where id = p_id and user_id = auth.uid();
  if found then return true; end if;
  if exists (select 1 from public.plenaria_clave where clave = p_clave) then
    update public.plenaria set hidden = true where id = p_id;
    return found;
  end if;
  return false;
end $$;

create or replace function public.ccm_clave_ok(p_clave text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.plenaria_clave where clave = p_clave);
$$;

-- 5. Buscar, sin importar mayúsculas ni tildes. p_cards: nombres de cartas que coinciden con la búsqueda.
create or replace function public.ccm_llano(t text) returns text language sql immutable set search_path = '' as $$
  select translate(lower(coalesce(t, '')), 'áéíóúüñàãâêôõç', 'aeiouunaaaeooc');
$$;
create or replace function public.ccm_plenaria(p_q text default '', p_cards text[] default '{}', p_lang text default '', p_before bigint default null)
returns table (id bigint, created_at timestamptz, title text, signature text, place text, lang text, cards text[], sparks text[], body text, retold boolean)
language sql stable set search_path = '' as $$
  select p.id, p.created_at, p.title, p.signature, p.place, p.lang, p.cards, p.sparks, p.body, p.retold
  from public.plenaria p
  where not p.hidden
    and (coalesce(p_lang, '') = '' or p.lang = p_lang)
    and (p_before is null or p.id < p_before)
    and (coalesce(p_q, '') = '' or p.cards && p_cards
      or strpos(public.ccm_llano(concat_ws(' ', p.title, p.signature, p.place, array_to_string(p.sparks, ' '), p.body)), public.ccm_llano(p_q)) > 0)
  order by p.id desc limit 20;
$$;

revoke all on function public.ccm_enviar_cuento(text, text, text, text, text[], boolean) from public, anon;
revoke all on function public.ccm_mis_cuentos() from public, anon;
grant execute on function public.ccm_enviar_cuento(text, text, text, text, text[], boolean), public.ccm_mis_cuentos() to authenticated;
grant execute on function public.ccm_quitar_cuento(bigint, text), public.ccm_clave_ok(text), public.ccm_llano(text), public.ccm_plenaria(text, text[], text, bigint) to anon, authenticated;

-- 6. La clave de cuidado
select clave as "CLAVE DE CUIDADO (guárdala)" from public.plenaria_clave;
