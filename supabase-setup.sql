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

-- 6) Supervisores con usuario + PIN (la app NO usa correo/contraseña)
-- Los PIN se guardan cifrados; la app solo accede a los datos a través de estas funciones,
-- que validan el PIN y limitan a cada supervisor a su área. 8 PIN erróneos = bloqueo de 15 min.
-- PIN iniciales: SUPERVISOR 1234 (todas), SEGURIDAD 2101, GAG 2202, GIM 2303, TÓPICO 2404, OTROS 2505.
-- Cámbialos desde la app: Supervisor (general) → Configuración → Usuarios supervisores.
create extension if not exists pgcrypto with schema extensions;
create table if not exists public.cs_supervisores (nombre text primary key, pin_hash text not null, area text not null default 'todas');
alter table public.cs_supervisores enable row level security;
create table if not exists public.cs_sup_intentos (nombre text not null, en timestamptz not null default now());
alter table public.cs_sup_intentos enable row level security;
create table if not exists public.cs_video_permisos (path text primary key, hasta timestamptz not null);
alter table public.cs_video_permisos enable row level security;
create or replace function public.cs_sup_valida(p_nombre text, p_pin text) returns text language plpgsql stable security definer set search_path = public, extensions as $$ declare a text; begin if (select count(*) from cs_sup_intentos where nombre = upper(p_nombre) and en > now() - interval '15 minutes') >= 8 then return null; end if; select s.area into a from cs_supervisores s where s.nombre = upper(p_nombre) and s.pin_hash = crypt(coalesce(p_pin, ''), s.pin_hash); return a; end $$;
revoke execute on function public.cs_sup_valida(text, text) from public, anon, authenticated;
create or replace function public.cs_sup_entrar(p_nombre text, p_pin text) returns text language plpgsql security definer set search_path = public, extensions as $$ declare a text; begin a := cs_sup_valida(p_nombre, p_pin); if a is null then insert into cs_sup_intentos(nombre) values (upper(p_nombre)); delete from cs_sup_intentos where en < now() - interval '1 day'; else delete from cs_sup_intentos where nombre = upper(p_nombre); end if; return a; end $$;
create or replace function public.cs_sup_nombres() returns table (nombre text, area text) language sql stable security definer set search_path = public as $$ select s.nombre, s.area from cs_supervisores s order by (s.area <> 'todas'), s.nombre $$;
create or replace function public.cs_eval_listar(p_nombre text, p_pin text, p_desde timestamptz) returns setof jsonb language plpgsql stable security definer set search_path = public, extensions as $$ declare a text := cs_sup_valida(p_nombre, p_pin); begin if a is null then raise exception 'acceso denegado'; end if; return query select jsonb_build_object('id', e.id, 'fecha', e.fecha, 'area', e.area, 'codigo', e.codigo, 'nombre', e.nombre, 'placa', e.placa, 'ruta', e.ruta, 'estado', e.estado, 'indice', e.indice, 'registro', e.registro, 'decision', e.decision, 'mini', e.mini, 'video_path', e.video_path) from cs_evaluaciones e where e.fecha >= p_desde and (a = 'todas' or e.area = a) order by e.fecha desc limit 1000; end $$;
create or replace function public.cs_eval_detalle(p_nombre text, p_pin text, p_id uuid) returns jsonb language plpgsql security definer set search_path = public, extensions as $$ declare a text := cs_sup_valida(p_nombre, p_pin); r record; begin if a is null then raise exception 'acceso denegado'; end if; select e.* into r from cs_evaluaciones e where e.id = p_id and (a = 'todas' or e.area = a); if not found then return null; end if; if r.video_path is not null then insert into cs_video_permisos(path, hasta) values (r.video_path, now() + interval '1 hour') on conflict (path) do update set hasta = excluded.hasta; delete from cs_video_permisos where hasta < now(); end if; return jsonb_build_object('miniaturas', r.miniaturas, 'capturas', r.capturas, 'firma', r.firma, 'video_path', r.video_path); end $$;
create or replace function public.cs_eval_decidir(p_nombre text, p_pin text, p_id uuid, p_decision jsonb) returns boolean language plpgsql security definer set search_path = public, extensions as $$ declare a text := cs_sup_valida(p_nombre, p_pin); begin if a is null then raise exception 'acceso denegado'; end if; update cs_evaluaciones e set decision = p_decision, decidido_en = now() where e.id = p_id and (a = 'todas' or e.area = a); return found; end $$;
create or replace function public.cs_config_guardar(p_nombre text, p_pin text, p_valores jsonb) returns void language plpgsql security definer set search_path = public, extensions as $$ begin if cs_sup_valida(p_nombre, p_pin) is distinct from 'todas' then raise exception 'acceso denegado'; end if; insert into cs_config(id, valores, actualizado_en) values (1, p_valores, now()) on conflict (id) do update set valores = excluded.valores, actualizado_en = now(); end $$;
create or replace function public.cs_sups_guardar(p_nombre text, p_pin text, p_sups jsonb) returns void language plpgsql security definer set search_path = public, extensions as $$ begin if cs_sup_valida(p_nombre, p_pin) is distinct from 'todas' then raise exception 'acceso denegado'; end if; delete from cs_supervisores where nombre not in (select upper(trim(x->>'name')) from jsonb_array_elements(p_sups) x); insert into cs_supervisores(nombre, pin_hash, area) select upper(trim(x->>'name')), crypt(x->>'pin', gen_salt('bf')), coalesce(nullif(x->>'area', ''), 'todas') from jsonb_array_elements(p_sups) x where coalesce(x->>'pin', '') <> '' on conflict (nombre) do update set pin_hash = excluded.pin_hash, area = excluded.area; update cs_supervisores s set area = coalesce(nullif(x->>'area', ''), 'todas') from jsonb_array_elements(p_sups) x where s.nombre = upper(trim(x->>'name')) and coalesce(x->>'pin', '') = ''; if not exists (select 1 from cs_supervisores where area = 'todas') then raise exception 'Debe existir al menos un supervisor general'; end if; end $$;
create or replace function public.cs_video_ok(p_path text) returns boolean language sql stable security definer set search_path = public as $$ select exists (select 1 from cs_video_permisos p where p.path = p_path and p.hasta > now()) $$;
grant execute on function public.cs_sup_entrar(text, text), public.cs_sup_nombres(), public.cs_eval_listar(text, text, timestamptz), public.cs_eval_detalle(text, text, uuid), public.cs_eval_decidir(text, text, uuid, jsonb), public.cs_config_guardar(text, text, jsonb), public.cs_sups_guardar(text, text, jsonb), public.cs_video_ok(text) to anon, authenticated;
drop policy if exists "cs videos ver con permiso" on storage.objects;
create policy "cs videos ver con permiso" on storage.objects for select to anon, authenticated using (bucket_id = 'cs-videos' and public.cs_video_ok(name));
insert into public.cs_supervisores(nombre, pin_hash, area) values ('SUPERVISOR', extensions.crypt('1234', extensions.gen_salt('bf')), 'todas'), ('SUPERVISOR SEGURIDAD', extensions.crypt('2101', extensions.gen_salt('bf')), 'seguridad'), ('SUPERVISOR GAG', extensions.crypt('2202', extensions.gen_salt('bf')), 'gag'), ('SUPERVISOR GIM', extensions.crypt('2303', extensions.gen_salt('bf')), 'gim'), ('SUPERVISOR TÓPICO', extensions.crypt('2404', extensions.gen_salt('bf')), 'topico'), ('SUPERVISOR OTROS', extensions.crypt('2505', extensions.gen_salt('bf')), 'otros') on conflict (nombre) do nothing;

-- 7) Envío en dos pasos: el celular registra la evaluación (sin video) y, al terminar de subir el video, lo enlaza
create or replace function public.cs_eval_video(p_id uuid, p_path text) returns boolean language plpgsql security definer set search_path = public as $$ begin update cs_evaluaciones e set video_path = p_path where e.id = p_id and e.video_path is null and p_path like e.area || '/%' and exists (select 1 from storage.objects o where o.bucket_id = 'cs-videos' and o.name = p_path); return found; end $$;
grant execute on function public.cs_eval_video(uuid, text) to anon, authenticated;

-- 8) Check en sitio sin PIN (todas las áreas menos GAG): solo si aún no tiene decisión y dentro de 24 h
create or replace function public.cs_eval_check(p_id uuid, p_decision jsonb) returns boolean language plpgsql security definer set search_path = public as $$ begin if coalesce(trim(p_decision->>'by'), '') = '' or (p_decision->>'decision') not in ('Autoriza salida', 'Autoriza con medidas (pausa / acompañante)', 'Cambio de conductor', 'No autoriza · derivado a SST') then return false; end if; update cs_evaluaciones e set decision = jsonb_build_object('by', left(upper(trim(p_decision->>'by')), 60), 'decision', p_decision->>'decision', 'note', left(coalesce(p_decision->>'note', ''), 300), 'at', coalesce(p_decision->>'at', now()::text), 'sitio', true), decidido_en = now() where e.id = p_id and e.area <> 'gag' and e.decision is null and e.fecha > now() - interval '24 hours'; return found; end $$; revoke all on function public.cs_eval_check(uuid, jsonb) from public; grant execute on function public.cs_eval_check(uuid, jsonb) to anon, authenticated;
