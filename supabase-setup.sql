-- =====================================================================
--  Conducción Segura 360 · Multiárea  —  configuración de Supabase
--  Ejecutar una sola vez en: Supabase → SQL Editor → New query → Run
--  (Puede usarse el mismo proyecto de GAG 360: las tablas tienen prefijo cs_)
-- =====================================================================

-- 0) Quién es supervisor: app_metadata.cs_area = 'todas' (general) o el id de su área
create or replace function public.cs_sup_area() returns text
language sql stable as $$ select auth.jwt()->'app_metadata'->>'cs_area' $$;
create or replace function public.cs_ve_area(a text) returns boolean
language sql stable as $$ select public.cs_sup_area() = 'todas' or public.cs_sup_area() = a $$;

-- 1) Evaluaciones -------------------------------------------------------
create table if not exists public.cs_evaluaciones (
  id            uuid primary key,
  fecha         timestamptz not null default now(),
  area          text not null,
  codigo        text not null,
  nombre        text not null,
  placa         text,
  ruta          text,
  estado        text not null check (estado in ('green','yellow','red')),
  indice        int,
  pvt_mediana   int,
  registro      jsonb not null default '{}'::jsonb,   -- respuestas, pruebas, alertas, datos del video
  mini          text,                                 -- miniatura del rostro (para la tabla)
  miniaturas    jsonb,                                -- fotogramas por paso
  capturas      jsonb,                                -- solo si el celular no puede grabar video
  firma         text,
  video_path    text,                                 -- ruta en el bucket cs-videos
  video_bytes   int,
  decision      jsonb,
  decidido_por  uuid references auth.users(id),
  decidido_en   timestamptz,
  creado_en     timestamptz not null default now()
);
create index if not exists cs_eval_fecha_idx  on public.cs_evaluaciones (fecha desc);
create index if not exists cs_eval_area_idx   on public.cs_evaluaciones (area, fecha desc);
create index if not exists cs_eval_codigo_idx on public.cs_evaluaciones (codigo, fecha desc);

alter table public.cs_evaluaciones enable row level security;

drop policy if exists "cs conductores registran" on public.cs_evaluaciones;
create policy "cs conductores registran" on public.cs_evaluaciones
  for insert to anon, authenticated with check (decision is null);



-- 2) Configuración compartida (umbrales + áreas/conductores/placas) ----
create table if not exists public.cs_config (
  id             int primary key check (id = 1),
  valores        jsonb not null default '{}'::jsonb,
  actualizado_en timestamptz not null default now()
);
alter table public.cs_config enable row level security;

drop policy if exists "cs config lectura" on public.cs_config;
create policy "cs config lectura" on public.cs_config
  for select to anon, authenticated using (true);



-- 3) Línea base de reacción por conductor (sin exponer la tabla) -------
create or replace function public.cs_linea_base(p_codigo text)
returns table (mediana int, n int)
language sql stable security definer set search_path = public as $$
  with u as (
    select pvt_mediana from public.cs_evaluaciones
    where codigo = p_codigo and estado = 'green' and pvt_mediana is not null
    order by fecha desc limit 10
  )
  select (percentile_cont(0.5) within group (order by pvt_mediana))::int, count(*)::int from u;
$$;
grant execute on function public.cs_linea_base(text) to anon, authenticated;

-- 4) Tiempo real para el panel del supervisor --------------------------
do $$ begin
  alter publication supabase_realtime add table public.cs_evaluaciones;
exception when duplicate_object then null; end $$;

-- 5) Bucket privado para los videos (máx. 50 MB por archivo) -----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('cs-videos', 'cs-videos', false, 52428800, array['video/webm','video/mp4'])
on conflict (id) do nothing;

drop policy if exists "cs videos subir" on storage.objects;
create policy "cs videos subir" on storage.objects
  for insert to anon, authenticated with check (bucket_id = 'cs-videos');



-- Permisos de supervisores (solo ven su área; solo el general edita la configuración y borra videos)
drop policy if exists "cs supervisores leen" on public.cs_evaluaciones;
create policy "cs supervisores leen" on public.cs_evaluaciones
  for select to authenticated using (public.cs_ve_area(area));
drop policy if exists "cs supervisores validan" on public.cs_evaluaciones;
create policy "cs supervisores validan" on public.cs_evaluaciones
  for update to authenticated using (public.cs_ve_area(area)) with check (public.cs_ve_area(area));
drop policy if exists "cs config insertar" on public.cs_config;
create policy "cs config insertar" on public.cs_config
  for insert to authenticated with check (public.cs_sup_area() = 'todas');
drop policy if exists "cs config editar" on public.cs_config;
create policy "cs config editar" on public.cs_config
  for update to authenticated using (public.cs_sup_area() = 'todas') with check (public.cs_sup_area() = 'todas');
drop policy if exists "cs videos ver" on storage.objects;
create policy "cs videos ver" on storage.objects
  for select to authenticated using (bucket_id = 'cs-videos' and public.cs_ve_area((storage.foldername(name))[1]));
drop policy if exists "cs videos borrar" on storage.objects;
create policy "cs videos borrar" on storage.objects
  for delete to authenticated using (bucket_id = 'cs-videos' and public.cs_sup_area() = 'todas');

-- 6) Supervisores
-- Créalos en Authentication → Users → Add user (correo + contraseña, marca Auto Confirm User).
-- Luego habilítalos con su nombre y área (seguridad, gag, gim, topico, otros o 'todas' para el general):
--   update auth.users
--      set raw_app_meta_data = raw_app_meta_data || '{"cs_nombre":"JUAN PEREZ","cs_area":"topico"}'
--    where email = 'juan.perez@empresa.com';
-- Un usuario sin cs_area no puede ver nada de esta app aunque exista en el proyecto.
