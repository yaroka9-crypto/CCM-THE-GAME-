-- Creando Cuentos Maravillosos: contar con la voz
-- Correr DESPUÉS de supabase-salas.sql. Pegar TODO en Supabase > SQL Editor > New query > Run.
-- Se puede correr más de una vez. Mientras no se corra, el juego sigue funcionando solo con texto.

-- 1. Carpeta privada para las grabaciones (máximo 10 MB cada una, solo audio)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('voces', 'voces', false, 10485760, array['audio/webm','audio/mp4','audio/ogg'])
on conflict (id) do update set public = false,
  file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- 2. Seguridad: cada grabación se guarda en SALA/JUGADOR/archivo
drop policy if exists ccm_voces_bucket on storage.buckets;
create policy ccm_voces_bucket on storage.buckets for select to authenticated
  using (id = 'voces');

-- Solo quien está en la sala puede escuchar
drop policy if exists ccm_voces_escuchar on storage.objects;
create policy ccm_voces_escuchar on storage.objects for select to authenticated
  using (bucket_id = 'voces' and public.ccm_is_member((storage.foldername(name))[1]));

-- Cada quien graba solo en su propia carpeta, dentro de una sala donde está
drop policy if exists ccm_voces_grabar on storage.objects;
create policy ccm_voces_grabar on storage.objects for insert to authenticated
  with check (bucket_id = 'voces'
    and public.ccm_is_member((storage.foldername(name))[1])
    and (storage.foldername(name))[2] = auth.uid()::text);

-- 3. Limpieza: las grabaciones NO se borran solas.
-- Para borrarlas: Supabase > Storage > voces > escoger la carpeta de la sala > Delete.
