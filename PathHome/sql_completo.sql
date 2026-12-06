-- PathHome: consolidación de los archivos SQL de supabase.
-- Ordenados por dependencias; algunas migraciones posteriores actualizan funciones creadas antes.
-- Ejecutar sobre una base nueva compatible con Supabase. En una base existente,
-- los CREATE TABLE iniciales y las migraciones deben revisarse contra el estado actual.


-- ============================================================================
-- Archivo fuente: schema.sql
-- ============================================================================

-- PathHome: perfiles y solicitudes de verificación.
-- Ejecutar una sola vez en Supabase > SQL Editor > New query.

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  account_type text not null default 'familia'
    check (account_type in ('familia', 'institucion', 'profesional')),
  full_name text not null,
  national_id text unique
    check (national_id ~ '^\d{3}-\d{7}-\d$'),
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.verification_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  account_type text not null
    check (account_type in ('institucion', 'profesional')),
  verification_code text,
  document_path text not null,
  status text not null default 'pendiente'
    check (status in ('pendiente', 'aprobada', 'rechazada')),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);

create index verification_requests_user_id_idx
  on public.verification_requests (user_id);

-- Crear el perfil al registrarse. El tipo se restringe a los tipos de cuenta
-- admitidos; ninguno de estos tipos concede permisos administrativos.
create function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  requested_type text := new.raw_user_meta_data ->> 'account_type';
begin
  insert into public.profiles (id, account_type, full_name, national_id, phone)
  values (
    new.id,
    case
      when requested_type in ('institucion', 'profesional') then requested_type
      else 'familia'
    end,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''),
      nullif(split_part(new.email, '@', 1), ''),
      'Usuario'
    ),
    nullif(trim(new.raw_user_meta_data ->> 'national_id'), ''),
    nullif(trim(new.raw_user_meta_data ->> 'phone'), '')
  );

  return new;
end;
$$;

revoke execute on function public.handle_new_user() from public, anon, authenticated;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

-- Mantener updated_at al modificar el perfil.
create function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute procedure public.set_updated_at();

alter table public.profiles enable row level security;
alter table public.verification_requests enable row level security;

revoke all on table public.profiles from anon, authenticated;
grant select on table public.profiles to authenticated;
grant update (full_name, national_id, phone) on table public.profiles to authenticated;

revoke all on table public.verification_requests from anon, authenticated;
grant select, insert on table public.verification_requests to authenticated;

create policy "Users read their own profile"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()));

create policy "Users update their own profile"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

create policy "Users read their own verification requests"
  on public.verification_requests for select to authenticated
  using (user_id = (select auth.uid()));

create policy "Eligible users submit pending verification requests"
  on public.verification_requests for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and status = 'pendiente'
    and document_path like (select auth.uid())::text || '/%'
    and exists (
      select 1
      from public.profiles
      where profiles.id = (select auth.uid())
        and profiles.account_type = verification_requests.account_type
        and profiles.account_type in ('institucion', 'profesional')
    )
  );

-- Para los documentos, crear primero un bucket privado llamado
-- verification-documents en Storage. La app debe guardar cada archivo bajo
-- una carpeta cuyo nombre sea el UUID del usuario (UUID/archivo.jpg).
create policy "Users upload their own verification documents"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'verification-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "Users read their own verification documents"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'verification-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );


-- ============================================================================
-- Archivo fuente: verification_profile_repair.sql
-- ============================================================================

-- Repair missing PathHome profiles and keep one profile per new Auth user.
-- Run once in Supabase SQL Editor.

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  requested_type text := new.raw_user_meta_data ->> 'account_type';
  requested_national_id text := nullif(trim(new.raw_user_meta_data ->> 'national_id'), '');
begin
  insert into public.profiles (id, account_type, full_name, national_id, phone)
  values (
    new.id,
    case
      when requested_type in ('institucion', 'profesional') then requested_type
      else 'familia'
    end,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''),
      nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
      'Usuario'
    ),
    case
      when requested_national_id ~ '^[0-9]{3}-[0-9]{7}-[0-9]$' then requested_national_id
      else null
    end,
    nullif(trim(new.raw_user_meta_data ->> 'phone'), '')
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

revoke execute on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

-- Backfill existing Auth users that were created before the trigger was active.
with missing_profiles as (
  select
    u.id,
    case
      when u.raw_user_meta_data ->> 'account_type' in ('institucion', 'profesional')
        then u.raw_user_meta_data ->> 'account_type'
      else 'familia'
    end as account_type,
    coalesce(
      nullif(trim(u.raw_user_meta_data ->> 'full_name'), ''),
      nullif(split_part(coalesce(u.email, ''), '@', 1), ''),
      'Usuario'
    ) as full_name,
    case
      when nullif(trim(u.raw_user_meta_data ->> 'national_id'), '') ~ '^[0-9]{3}-[0-9]{7}-[0-9]$'
        then nullif(trim(u.raw_user_meta_data ->> 'national_id'), '')
      else null
    end as national_id,
    nullif(trim(u.raw_user_meta_data ->> 'phone'), '') as phone
  from auth.users u
  where not exists (
    select 1 from public.profiles p where p.id = u.id
  )
), ranked_profiles as (
  select
    missing_profiles.*,
    row_number() over (partition by national_id order by id) as national_id_rank
  from missing_profiles
)
insert into public.profiles (id, account_type, full_name, national_id, phone)
select
  ranked_profiles.id,
  ranked_profiles.account_type,
  ranked_profiles.full_name,
  case
    when ranked_profiles.national_id is not null
      and ranked_profiles.national_id_rank = 1
      and not exists (
        select 1
        from public.profiles existing
        where existing.national_id = ranked_profiles.national_id
      )
      then ranked_profiles.national_id
    else null
  end,
  ranked_profiles.phone
from ranked_profiles
on conflict (id) do nothing;


-- ============================================================================
-- Archivo fuente: admin_setup.sql
-- ============================================================================

-- PathHome: habilita permisos administrativos.
-- Ejecuta este archivo en Supabase > SQL Editor después de schema.sql.

alter table public.profiles
  add column if not exists is_admin boolean not null default false;

-- Las cuentas creadas con Google no tienen cédula hasta que la completen.
alter table public.profiles alter column national_id drop not null;

-- Asegura que el perfil también pueda crearse para registros sociales.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  requested_type text := new.raw_user_meta_data ->> 'account_type';
begin
  insert into public.profiles (id, account_type, full_name, national_id, phone)
  values (
    new.id,
    case
      when requested_type in ('institucion', 'profesional') then requested_type
      else 'familia'
    end,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''),
      nullif(split_part(new.email, '@', 1), ''),
      'Usuario'
    ),
    nullif(trim(new.raw_user_meta_data ->> 'national_id'), ''),
    nullif(trim(new.raw_user_meta_data ->> 'phone'), '')
  );

  return new;
end;
$$;

revoke execute on function public.handle_new_user() from public, anon, authenticated;

create or replace function public.is_pathhome_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where profiles.id = (select auth.uid())
      and profiles.is_admin = true
  );
$$;

revoke all on function public.is_pathhome_admin() from public, anon;
grant execute on function public.is_pathhome_admin() to authenticated;

drop policy if exists "Admins read all profiles" on public.profiles;
create policy "Admins read all profiles"
  on public.profiles for select to authenticated
  using ((select public.is_pathhome_admin()));

drop policy if exists "Admins read all verification requests" on public.verification_requests;
create policy "Admins read all verification requests"
  on public.verification_requests for select to authenticated
  using ((select public.is_pathhome_admin()));

grant update (status, reviewed_at) on public.verification_requests to authenticated;

drop policy if exists "Admins review pending verification requests" on public.verification_requests;
create policy "Admins review pending verification requests"
  on public.verification_requests for update to authenticated
  using (
    (select public.is_pathhome_admin())
    and status = 'pendiente'
  )
  with check (
    (select public.is_pathhome_admin())
    and status in ('aprobada', 'rechazada')
    and reviewed_at is not null
  );

drop policy if exists "Admins read verification documents" on storage.objects;
create policy "Admins read verification documents"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'verification-documents'
    and (select public.is_pathhome_admin())
  );

-- Datos de solicitudes para el panel. La función expone correo y perfil solo
-- a administradores, sin abrir auth.users al cliente.
create or replace function public.admin_list_verification_requests()
returns table (
  id uuid,
  user_id uuid,
  account_type text,
  verification_code text,
  document_path text,
  status text,
  created_at timestamptz,
  reviewed_at timestamptz,
  email text,
  full_name text,
  national_id text,
  phone text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    request.id,
    request.user_id,
    request.account_type,
    request.verification_code,
    request.document_path,
    request.status,
    request.created_at,
    request.reviewed_at,
    auth_user.email::text,
    profile.full_name,
    profile.national_id,
    profile.phone
  from public.verification_requests as request
  join public.profiles as profile on profile.id = request.user_id
  join auth.users as auth_user on auth_user.id = request.user_id
  where public.is_pathhome_admin()
  order by request.created_at desc;
$$;

revoke all on function public.admin_list_verification_requests() from public, anon;
grant execute on function public.admin_list_verification_requests() to authenticated;

-- Directorio para la pantalla Usuarios. Devuelve el estado de la solicitud
-- más reciente para que el rol pendiente no aparezca como habilitado.
create or replace function public.admin_list_users()
returns table (
  id uuid,
  email text,
  full_name text,
  account_type text,
  created_at timestamptz,
  is_admin boolean,
  verification_status text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    profile.id,
    auth_user.email::text,
    profile.full_name,
    profile.account_type,
    profile.created_at,
    profile.is_admin,
    latest_request.status
  from public.profiles as profile
  join auth.users as auth_user on auth_user.id = profile.id
  left join lateral (
    select request.status
    from public.verification_requests as request
    where request.user_id = profile.id
      and request.account_type = profile.account_type
    order by request.created_at desc
    limit 1
  ) as latest_request on true
  where public.is_pathhome_admin()
  order by profile.created_at desc;
$$;

revoke all on function public.admin_list_users() from public, anon;
grant execute on function public.admin_list_users() to authenticated;

-- Después de crear la cuenta desde el formulario de PathHome, cambia el correo
-- de ejemplo por el correo exacto de esa cuenta y ejecuta esta consulta:
update public.profiles
set is_admin = true
where id in (
  select id
  from auth.users
  where lower(email) = lower('PON_AQUI_EL_CORREO_DEL_ADMIN')
);


-- ============================================================================
-- Archivo fuente: admin_change_user_role.sql
-- ============================================================================

-- Permite al administrador cambiar el tipo de cuenta sin conceder privilegios admin.
-- Ejecutar en Supabase SQL Editor después de admin_setup.sql.

create or replace function public.admin_change_user_role(
  target_user_id uuid,
  new_account_type text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_pathhome_admin() then
    raise exception 'Solo un administrador puede cambiar los roles.' using errcode = '42501';
  end if;

  if new_account_type is null or new_account_type not in ('familia', 'profesional', 'institucion') then
    raise exception 'El rol seleccionado no es válido.' using errcode = '22023';
  end if;

  if target_user_id = (select auth.uid()) then
    raise exception 'No puedes cambiar tu propio rol administrativo.' using errcode = '42501';
  end if;

  update public.profiles
  set account_type = new_account_type
  where id = target_user_id
    and is_admin = false;

  if not found then
    raise exception 'No se encontró una cuenta editable.' using errcode = 'P0002';
  end if;
end;
$$;

revoke all on function public.admin_change_user_role(uuid, text) from public, anon;
grant execute on function public.admin_change_user_role(uuid, text) to authenticated;


-- ============================================================================
-- Archivo fuente: family_profile.sql
-- ============================================================================

-- Perfil familiar: foto privada almacenada por usuario.
alter table public.profiles add column if not exists avatar_path text;
grant update (full_name, avatar_path) on public.profiles to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-photos', 'profile-photos', false, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

drop policy if exists "Users read own profile photo" on storage.objects;
create policy "Users read own profile photo"
  on storage.objects for select to authenticated
  using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);

drop policy if exists "Users upload own profile photo" on storage.objects;
create policy "Users upload own profile photo"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);

drop policy if exists "Users replace own profile photo" on storage.objects;
create policy "Users replace own profile photo"
  on storage.objects for update to authenticated
  using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);

drop policy if exists "Users delete own profile photo" on storage.objects;
create policy "Users delete own profile photo"
  on storage.objects for delete to authenticated
  using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);


-- ============================================================================
-- Archivo fuente: family_cases.sql
-- ============================================================================

-- PathHome: expedientes familiares, documentos privados y citas.
-- Ejecutar después de schema.sql y admin_setup.sql.
create table if not exists public.family_cases (
  family_id uuid primary key references public.profiles(id) on delete cascade,
  status text not null default 'pendiente' check (status in ('pendiente','aprobada','rechazada')),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.family_documents (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.profiles(id) on delete cascade,
  name text not null,
  document_type text not null,
  storage_path text not null unique,
  created_at timestamptz not null default now()
);
create table if not exists public.family_appointments (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.profiles(id) on delete cascade,
  psychologist_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  title text not null,
  appointment_date date not null,
  appointment_time time not null,
  note text,
  created_at timestamptz not null default now()
);
alter table public.family_cases enable row level security;
alter table public.family_documents enable row level security;
alter table public.family_appointments enable row level security;
revoke all on public.family_cases, public.family_documents, public.family_appointments from anon, authenticated;
grant select, insert, update on public.family_documents to authenticated;
grant select, insert, update on public.family_cases to authenticated;
grant select, insert on public.family_appointments to authenticated;
drop policy if exists "Families manage their documents" on public.family_documents;
create policy "Families manage their documents" on public.family_documents for all to authenticated
 using (family_id = (select auth.uid())) with check (family_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'familia'));
drop policy if exists "Admin reads family documents" on public.family_documents;
create policy "Admin reads family documents" on public.family_documents for select to authenticated using ((select public.is_pathhome_admin()));
drop policy if exists "Psychologists read family documents" on public.family_documents;
create policy "Psychologists read family documents" on public.family_documents for select to authenticated using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional') and exists (select 1 from public.family_cases c where c.family_id = family_documents.family_id and c.status = 'aprobada'));
drop policy if exists "Admin manages family approvals" on public.family_cases;
create policy "Admin manages family approvals" on public.family_cases for all to authenticated using ((select public.is_pathhome_admin())) with check ((select public.is_pathhome_admin()));
drop policy if exists "Families read their approval" on public.family_cases;
create policy "Families read their approval" on public.family_cases for select to authenticated using (family_id = (select auth.uid()));
drop policy if exists "Psychologists read approved families" on public.family_cases;
create policy "Psychologists read approved families" on public.family_cases for select to authenticated using (status = 'aprobada' and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional'));
drop policy if exists "Families read own appointments" on public.family_appointments;
create policy "Families read own appointments" on public.family_appointments for select to authenticated using (family_id = (select auth.uid()));
drop policy if exists "Psychologists read their scheduled appointments" on public.family_appointments;
create policy "Psychologists read their scheduled appointments" on public.family_appointments for select to authenticated using (psychologist_id = (select auth.uid()));
drop policy if exists "Psychologists schedule approved families" on public.family_appointments;
create policy "Psychologists schedule approved families" on public.family_appointments for insert to authenticated with check (psychologist_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional') and exists (select 1 from public.family_cases c where c.family_id = family_appointments.family_id and c.status = 'aprobada'));
insert into storage.buckets (id, name, public) values ('family-documents','family-documents',false) on conflict (id) do nothing;
drop policy if exists "Families upload own documents" on storage.objects;
create policy "Families upload own documents" on storage.objects for insert to authenticated with check (bucket_id = 'family-documents' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Families read own documents" on storage.objects;
create policy "Families read own documents" on storage.objects for select to authenticated using (bucket_id = 'family-documents' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Admin reads family document files" on storage.objects;
create policy "Admin reads family document files" on storage.objects for select to authenticated using (bucket_id = 'family-documents' and (select public.is_pathhome_admin()));
drop policy if exists "Psychologists read approved family files" on storage.objects;
create policy "Psychologists read approved family files" on storage.objects for select to authenticated using (bucket_id = 'family-documents' and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional') and exists (select 1 from public.family_cases c where c.family_id::text = (storage.foldername(name))[1] and c.status = 'aprobada'));
create or replace function public.admin_list_family_cases()
returns table(family_id uuid, full_name text, email text, status text, approved_at timestamptz, documents jsonb)
language sql stable security definer set search_path = '' as $$
 select p.id, p.full_name, u.email::text, coalesce(c.status,'pendiente'), c.reviewed_at,
 coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id=p.id),'[]'::jsonb)
 from public.profiles p join auth.users u on u.id=p.id left join public.family_cases c on c.family_id=p.id
 where p.account_type='familia' and public.is_pathhome_admin()
 and exists (select 1 from public.family_documents d where d.family_id = p.id)
 order by p.created_at desc;
$$;
create or replace function public.psychologist_list_approved_families()
returns table(family_id uuid, full_name text, email text, status text, approved_at timestamptz, documents jsonb)
language sql stable security definer set search_path = '' as $$
 select p.id, p.full_name, u.email::text, c.status, c.reviewed_at,
 coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id=p.id),'[]'::jsonb)
 from public.family_cases c join public.profiles p on p.id=c.family_id join auth.users u on u.id=p.id
 where c.status='aprobada' and exists(select 1 from public.profiles me where me.id=auth.uid() and me.account_type='profesional');
$$;
revoke all on function public.admin_list_family_cases(), public.psychologist_list_approved_families() from public, anon;
grant execute on function public.admin_list_family_cases(), public.psychologist_list_approved_families() to authenticated;

-- Operaciones CRUD para citas y mantenimiento de documentos.
grant select, insert, update, delete on public.family_appointments to authenticated;
drop policy if exists "Psychologists update their scheduled appointments" on public.family_appointments;
create policy "Psychologists update their scheduled appointments" on public.family_appointments for update to authenticated
 using (psychologist_id = (select auth.uid()))
 with check (psychologist_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional') and exists (select 1 from public.family_cases c where c.family_id = family_appointments.family_id and c.status = 'aprobada'));
drop policy if exists "Psychologists delete their scheduled appointments" on public.family_appointments;
create policy "Psychologists delete their scheduled appointments" on public.family_appointments for delete to authenticated
 using (psychologist_id = (select auth.uid()));
drop policy if exists "Families delete own document files" on storage.objects;
create policy "Families delete own document files" on storage.objects for delete to authenticated
 using (bucket_id = 'family-documents' and (storage.foldername(name))[1] = (select auth.uid())::text);

create or replace function public.psychologist_list_family_appointments()
returns table(id uuid, family_id uuid, psychologist_id uuid, title text, appointment_date date, appointment_time time, note text, created_at timestamptz, family_name text)
language sql stable security definer set search_path = '' as $$
 select a.id, a.family_id, a.psychologist_id, a.title, a.appointment_date, a.appointment_time, a.note, a.created_at, p.full_name
 from public.family_appointments a
 join public.profiles p on p.id = a.family_id
 where a.psychologist_id = auth.uid()
 and exists(select 1 from public.profiles me where me.id=auth.uid() and me.account_type='profesional')
 order by a.appointment_date, a.appointment_time;
$$;
revoke all on function public.psychologist_list_family_appointments() from public, anon;
grant execute on function public.psychologist_list_family_appointments() to authenticated;


grant delete on public.family_documents, public.family_cases to authenticated;


-- ============================================================================
-- Archivo fuente: institution_family_review.sql
-- ============================================================================

-- PathHome: las instituciones revisan los expedientes enviados por las familias.
-- Ejecutar después de schema.sql, admin_setup.sql y family_cases.sql.

create or replace function public.is_pathhome_institution()
returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.profiles p
    join public.verification_requests v on v.user_id = p.id
    where p.id = auth.uid()
      and p.account_type = 'institucion'
      and v.account_type = 'institucion'
      and v.status = 'aprobada'
  );
$$;
revoke all on function public.is_pathhome_institution() from public, anon;
grant execute on function public.is_pathhome_institution() to authenticated;

-- Admin mantiene consulta de expedientes; la institución recibe permisos de revisión.
drop policy if exists "Admin manages family approvals" on public.family_cases;
drop policy if exists "Institutions read family documents" on public.family_documents;
create policy "Institutions read family documents" on public.family_documents
  for select to authenticated
  using ((select public.is_pathhome_institution()));

drop policy if exists "Institutions read family files" on storage.objects;
create policy "Institutions read family files" on storage.objects
  for select to authenticated
  using (bucket_id = 'family-documents' and (select public.is_pathhome_institution()));

drop policy if exists "Institutions read family cases" on public.family_cases;
create policy "Institutions read family cases" on public.family_cases
  for select to authenticated
  using ((select public.is_pathhome_institution()));

drop policy if exists "Institutions create family reviews" on public.family_cases;
create policy "Institutions create family reviews" on public.family_cases
  for insert to authenticated
  with check (
    (select public.is_pathhome_institution())
    and status in ('aprobada', 'rechazada')
    and exists (select 1 from public.family_documents d where d.family_id = family_cases.family_id)
  );

drop policy if exists "Institutions update family reviews" on public.family_cases;
create policy "Institutions update family reviews" on public.family_cases
  for update to authenticated
  using ((select public.is_pathhome_institution()))
  with check (
    (select public.is_pathhome_institution())
    and status in ('aprobada', 'rechazada')
    and exists (select 1 from public.family_documents d where d.family_id = family_cases.family_id)
  );

-- Solo las instituciones verificadas pueden listar expedientes y cambiar su estado.
create or replace function public.institution_list_family_cases()
returns table(family_id uuid, full_name text, email text, status text, approved_at timestamptz, documents jsonb)
language sql stable security definer set search_path = '' as $$
  select p.id, p.full_name, u.email::text, coalesce(c.status, 'pendiente'), c.reviewed_at,
    coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id = p.id), '[]'::jsonb)
  from public.profiles p
  join auth.users u on u.id = p.id
  left join public.family_cases c on c.family_id = p.id
  where p.account_type = 'familia'
    and public.is_pathhome_institution()
    and exists (select 1 from public.family_documents d where d.family_id = p.id)
  order by p.created_at desc;
$$;

create or replace function public.institution_review_family_case(target_family_id uuid, new_status text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_pathhome_institution() then
    raise exception 'Solo una institución verificada puede revisar expedientes familiares.' using errcode = '42501';
  end if;
  if new_status not in ('aprobada', 'rechazada') then
    raise exception 'Estado de revisión no válido.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.profiles p where p.id = target_family_id and p.account_type = 'familia')
     or not exists (select 1 from public.family_documents d where d.family_id = target_family_id) then
    raise exception 'No se encontró el expediente familiar.' using errcode = 'P0002';
  end if;
  insert into public.family_cases (family_id, status, reviewed_at)
  values (target_family_id, new_status, now())
  on conflict (family_id) do update set status = excluded.status, reviewed_at = excluded.reviewed_at;
end;
$$;

revoke all on function public.institution_list_family_cases() from public, anon;
revoke all on function public.institution_review_family_case(uuid, text) from public, anon;
grant execute on function public.institution_list_family_cases() to authenticated;
grant execute on function public.institution_review_family_case(uuid, text) to authenticated;


-- ============================================================================
-- Archivo fuente: family_notifications.sql
-- ============================================================================

-- Notifications stored for each family. Run after schema.sql and family_cases.sql.
create table if not exists public.family_notifications (
  id uuid primary key default gen_random_uuid(),
  family_id uuid not null references public.profiles(id) on delete cascade,
  category text not null check (category in ('documento', 'cita', 'sistema')),
  title text not null,
  message text not null,
  created_at timestamptz not null default now(),
  read_at timestamptz,
  related_family_id uuid references public.profiles(id) on delete set null
);

alter table public.family_notifications
  add column if not exists related_family_id uuid references public.profiles(id) on delete set null;

create index if not exists family_notifications_family_created_idx
  on public.family_notifications (family_id, created_at desc);

alter table public.family_notifications enable row level security;
revoke all on public.family_notifications from anon, authenticated;
grant select, update (read_at) on public.family_notifications to authenticated;

drop policy if exists "Families read their notifications" on public.family_notifications;
create policy "Families read their notifications"
  on public.family_notifications for select to authenticated
  using (family_id = (select auth.uid()));

drop policy if exists "Families mark their notifications as read" on public.family_notifications;
create policy "Families mark their notifications as read"
  on public.family_notifications for update to authenticated
  using (family_id = (select auth.uid()))
  with check (family_id = (select auth.uid()));

create or replace function public.notify_family_document_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE'
    and old.name is not distinct from new.name
    and old.document_type is not distinct from new.document_type
    and old.storage_path is not distinct from new.storage_path then
    return new;
  end if;

  insert into public.family_notifications (family_id, category, title, message)
  values (
    new.family_id,
    'documento',
    case when tg_op = 'INSERT' then 'Documento recibido' else 'Documento actualizado' end,
    new.document_type || case when tg_op = 'INSERT' then ' se agregó' else ' se actualizó' end || ' en tu expediente.'
  );
  return new;
end;
$$;

revoke all on function public.notify_family_document_change() from public, anon, authenticated;
drop trigger if exists family_document_notification on public.family_documents;
create trigger family_document_notification
  after insert or update on public.family_documents
  for each row execute function public.notify_family_document_change();

create or replace function public.notify_family_case_review()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status not in ('aprobada', 'rechazada')
    or (tg_op = 'UPDATE' and old.status is not distinct from new.status) then
    return new;
  end if;

  insert into public.family_notifications (family_id, category, title, message)
  values (
    new.family_id,
    'sistema',
    case when new.status = 'aprobada' then 'Familia aceptada' else 'Revisión del expediente' end,
    case when new.status = 'aprobada'
      then 'El administrador aceptó tu expediente. El psicólogo podrá agendar una cita.'
      else 'El administrador revisó tu expediente. Consulta tus documentos para ver qué debes actualizar.'
    end
  );
  if new.status = 'aprobada' then
    insert into public.family_notifications (family_id, related_family_id, category, title, message)
    select professional.id, new.family_id, 'sistema', 'Familia lista para evaluación',
      'El expediente de ' || family.full_name || ' fue aceptado por el administrador. Puedes agendarle una cita.'
    from public.profiles professional
    cross join public.profiles family
    where professional.account_type = 'profesional'
      and family.id = new.family_id;
  end if;
  return new;
end;
$$;

revoke all on function public.notify_family_case_review() from public, anon, authenticated;
drop trigger if exists family_case_review_notification on public.family_cases;
create trigger family_case_review_notification
  after insert or update of status on public.family_cases
  for each row execute function public.notify_family_case_review();

create or replace function public.notify_family_appointment_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_family_id uuid;
  notification_title text;
  notification_message text;
begin
  if tg_op = 'DELETE' then
    target_family_id := old.family_id;
    notification_title := 'Cita cancelada';
    notification_message := 'La cita "' || old.title || '" del ' || to_char(old.appointment_date, 'DD/MM/YYYY') || ' fue cancelada.';
    insert into public.family_notifications (family_id, category, title, message)
    values (target_family_id, 'cita', notification_title, notification_message);
    insert into public.family_notifications (family_id, category, title, message)
    values (old.psychologist_id, 'cita', 'Cita cancelada', 'La cita con una familia fue cancelada.');
    return old;
  end if;

  if tg_op = 'UPDATE'
    and old.title is not distinct from new.title
    and old.appointment_date is not distinct from new.appointment_date
    and old.appointment_time is not distinct from new.appointment_time
    and old.note is not distinct from new.note then
    return new;
  end if;

  target_family_id := new.family_id;
  notification_title := case when tg_op = 'INSERT' then 'Nueva cita agendada' else 'Cita actualizada' end;
  notification_message := '"' || new.title || '" está programada para el ' || to_char(new.appointment_date, 'DD/MM/YYYY') || ' a las ' || left(new.appointment_time::text, 5) || '.';
  insert into public.family_notifications (family_id, category, title, message)
  values (target_family_id, 'cita', notification_title, notification_message);
  insert into public.family_notifications (family_id, category, title, message)
  values (
    new.psychologist_id,
    'cita',
    case when tg_op = 'INSERT' then 'Cita agendada' else 'Cita actualizada' end,
    'La agenda de una familia fue ' || case when tg_op = 'INSERT' then 'actualizada con una nueva cita.' else 'actualizada.' end
  );
  return new;
end;
$$;

revoke all on function public.notify_family_appointment_change() from public, anon, authenticated;
drop trigger if exists family_appointment_notification on public.family_appointments;
create trigger family_appointment_notification
  after insert or update or delete on public.family_appointments
  for each row execute function public.notify_family_appointment_change();

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'family_notifications'
    ) then
    alter publication supabase_realtime add table public.family_notifications;
  end if;
end;
$$;

-- Backfill current records so installing this module does not leave the inbox empty.
insert into public.family_notifications (family_id, category, title, message, created_at)
select d.family_id, 'documento', 'Documento recibido', d.document_type || ' se agregó en tu expediente.', d.created_at
from public.family_documents d
where not exists (
  select 1 from public.family_notifications n
  where n.family_id = d.family_id and n.category = 'documento'
    and n.title = 'Documento recibido'
    and n.message = d.document_type || ' se agregó en tu expediente.'
    and n.created_at = d.created_at
);

insert into public.family_notifications (family_id, category, title, message, created_at)
select c.family_id, 'sistema', 'Familia aceptada',
  'El administrador aceptó tu expediente. El psicólogo podrá agendar una cita.',
  coalesce(c.reviewed_at, c.created_at)
from public.family_cases c
where c.status = 'aprobada'
  and not exists (
    select 1 from public.family_notifications n
    where n.family_id = c.family_id and n.category = 'sistema'
      and n.title = 'Familia aceptada'
      and n.created_at = coalesce(c.reviewed_at, c.created_at)
  );

insert into public.family_notifications (family_id, category, title, message, created_at)
select p.id, 'sistema', 'Familia lista para evaluación',
  'Un expediente fue aceptado por el administrador y está disponible para agendar una cita.',
  coalesce(c.reviewed_at, c.created_at)
from public.family_cases c
cross join public.profiles p
where c.status = 'aprobada' and p.account_type = 'profesional'
  and not exists (
    select 1 from public.family_notifications n
    where n.family_id = p.id and n.category = 'sistema'
      and n.title = 'Familia lista para evaluación'
      and n.created_at = coalesce(c.reviewed_at, c.created_at)
  );

insert into public.family_notifications (family_id, category, title, message, created_at)
select a.family_id, 'cita', 'Nueva cita agendada',
  '"' || a.title || '" está programada para el ' || to_char(a.appointment_date, 'DD/MM/YYYY') || ' a las ' || left(a.appointment_time::text, 5) || '.',
  a.created_at
from public.family_appointments a
where a.appointment_date >= current_date
  and not exists (
    select 1 from public.family_notifications n
    where n.family_id = a.family_id and n.category = 'cita'
      and n.title = 'Nueva cita agendada' and n.created_at = a.created_at
  );

insert into public.family_notifications (family_id, category, title, message, created_at)
select a.psychologist_id, 'cita', 'Cita agendada',
  'La agenda de una familia fue actualizada con una nueva cita.', a.created_at
from public.family_appointments a
where a.appointment_date >= current_date
  and not exists (
    select 1 from public.family_notifications n
    where n.family_id = a.psychologist_id and n.category = 'cita'
      and n.title = 'Cita agendada' and n.created_at = a.created_at
  );


-- ============================================================================
-- Archivo fuente: family_document_upload_fix.sql
-- ============================================================================

-- Repara los triggers de notificaciones sin volver a crear tablas ni borrar datos.
-- Ejecutar en Supabase si ya se había aplicado family_notifications.sql.
create or replace function public.notify_family_document_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE'
    and old.name is not distinct from new.name
    and old.document_type is not distinct from new.document_type
    and old.storage_path is not distinct from new.storage_path then
    return new;
  end if;

  insert into public.family_notifications (family_id, category, title, message)
  values (
    new.family_id,
    'documento',
    case when tg_op = 'INSERT' then 'Documento recibido' else 'Documento actualizado' end,
    new.document_type || case when tg_op = 'INSERT' then ' se agregó' else ' se actualizó' end || ' en tu expediente.'
  );
  return new;
end;
$$;

create or replace function public.notify_family_case_review()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status not in ('aprobada', 'rechazada')
    or (tg_op = 'UPDATE' and old.status is not distinct from new.status) then
    return new;
  end if;

  insert into public.family_notifications (family_id, category, title, message)
  values (
    new.family_id,
    'sistema',
    case when new.status = 'aprobada' then 'Familia aceptada' else 'Revisión del expediente' end,
    case when new.status = 'aprobada'
      then 'El administrador aceptó tu expediente. El psicólogo podrá agendar una cita.'
      else 'El administrador revisó tu expediente. Consulta tus documentos para ver qué debes actualizar.'
    end
  );

  if new.status = 'aprobada' then
    insert into public.family_notifications (family_id, category, title, message)
    select p.id, 'sistema', 'Familia lista para evaluación',
      'Un expediente fue aceptado por el administrador y está disponible para agendar una cita.'
    from public.profiles p
    where p.account_type = 'profesional';
  end if;
  return new;
end;
$$;


-- ============================================================================
-- Archivo fuente: family_psychological_reports.sql
-- ============================================================================

-- Flujo de asistencia, informe psicológico y resolución institucional.
-- Ejecutar después de family_cases.sql, family_notifications.sql e institution_family_review.sql.

alter table public.family_appointments
  add column if not exists attended_at timestamptz;

create table if not exists public.family_psych_reports (
  id uuid primary key default gen_random_uuid(),
  appointment_id uuid not null unique references public.family_appointments(id) on delete cascade,
  family_id uuid not null references public.profiles(id) on delete cascade,
  psychologist_id uuid not null references public.profiles(id) on delete cascade,
  observations text not null,
  strengths text not null,
  concerns text not null,
  recommendation text not null,
  status text not null default 'pendiente' check (status in ('pendiente','aceptada','rechazada')),
  decision_reason text,
  decided_by uuid references public.profiles(id) on delete set null,
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists family_psych_reports_family_created_idx
  on public.family_psych_reports (family_id, created_at desc);
alter table public.family_psych_reports add column if not exists updated_at timestamptz;
update public.family_psych_reports set updated_at = created_at where updated_at is null;
alter table public.family_psych_reports alter column updated_at set default now();
alter table public.family_psych_reports alter column updated_at set not null;
alter table public.family_psych_reports enable row level security;
revoke all on public.family_psych_reports from anon, authenticated;

-- Conserva un marcador de reinicio si se elimina el informe más reciente, para
-- que una decisión antigua no vuelva a habilitar el catálogo por accidente.
create table if not exists public.family_psych_report_resets (
  family_id uuid primary key references public.profiles(id) on delete cascade,
  updated_at timestamptz not null default now()
);
alter table public.family_psych_report_resets enable row level security;
revoke all on public.family_psych_report_resets from anon, authenticated;

-- Reemplaza la función para incluir la confirmación de asistencia.
drop function if exists public.psychologist_list_family_appointments();
create function public.psychologist_list_family_appointments()
returns table(id uuid, family_id uuid, psychologist_id uuid, title text, appointment_date date, appointment_time time, note text, created_at timestamptz, family_name text, attended_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select a.id, a.family_id, a.psychologist_id, a.title, a.appointment_date, a.appointment_time, a.note, a.created_at, p.full_name, a.attended_at
  from public.family_appointments a
  join public.profiles p on p.id = a.family_id
  where a.psychologist_id = auth.uid()
    and exists (select 1 from public.profiles me where me.id = auth.uid() and me.account_type = 'profesional')
  order by a.appointment_date, a.appointment_time;
$$;
revoke all on function public.psychologist_list_family_appointments() from public, anon;
grant execute on function public.psychologist_list_family_appointments() to authenticated;

create or replace function public.psychologist_confirm_family_attendance(target_appointment_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare target_family_id uuid;
begin
  update public.family_appointments a set attended_at = now()
  where a.id = target_appointment_id and a.psychologist_id = auth.uid()
    and a.attended_at is null
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional');
  if not found then raise exception 'No se encontró una cita asignada a tu cuenta.' using errcode = 'P0002'; end if;
  select a.family_id into target_family_id from public.family_appointments a where a.id = target_appointment_id;
  insert into public.family_notifications (family_id, related_family_id, category, title, message)
  values (target_family_id, target_family_id, 'cita', 'Asistencia a la cita confirmada', 'El psicólogo confirmó que asististe a la cita. La cita ya no aparece entre tus próximas citas.');
end;
$$;

create or replace function public.psychologist_submit_family_report(
  target_appointment_id uuid, report_observations text, report_strengths text,
  report_concerns text, report_recommendation text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare appointment_row public.family_appointments%rowtype; report_id uuid;
begin
  select * into appointment_row from public.family_appointments a
  where a.id = target_appointment_id and a.psychologist_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional')
  for update;
  if not found then raise exception 'No se encontró una cita asignada a tu cuenta.' using errcode = 'P0002'; end if;
  if appointment_row.attended_at is null then raise exception 'Confirma primero que la familia asistió a la cita.' using errcode = '23514'; end if;
  if coalesce(trim(report_observations),'') = '' or coalesce(trim(report_strengths),'') = '' or coalesce(trim(report_concerns),'') = '' or coalesce(trim(report_recommendation),'') = '' then
    raise exception 'Completa las observaciones, fortalezas, aspectos por atender y recomendación.' using errcode = '22023';
  end if;
  insert into public.family_psych_reports (appointment_id, family_id, psychologist_id, observations, strengths, concerns, recommendation)
  values (appointment_row.id, appointment_row.family_id, auth.uid(), trim(report_observations), trim(report_strengths), trim(report_concerns), trim(report_recommendation))
  returning id into report_id;
  return report_id;
end;
$$;

create or replace function public.psychologist_list_family_reports()
returns table(id uuid, appointment_id uuid, family_id uuid, psychologist_id uuid, family_name text, appointment_date date, appointment_time time, observations text, strengths text, concerns text, recommendation text, status text, decision_reason text, decided_at timestamptz, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select r.id, r.appointment_id, r.family_id, r.psychologist_id, p.full_name, a.appointment_date, a.appointment_time,
    r.observations, r.strengths, r.concerns, r.recommendation, r.status, r.decision_reason, r.decided_at, r.created_at
  from public.family_psych_reports r
  join public.profiles p on p.id = r.family_id
  join public.family_appointments a on a.id = r.appointment_id
  where r.psychologist_id = auth.uid()
    and exists (select 1 from public.profiles me where me.id = auth.uid() and me.account_type = 'profesional')
  order by r.updated_at desc;
$$;

create or replace function public.institution_list_psych_reports()
returns table(id uuid, appointment_id uuid, family_id uuid, psychologist_id uuid, family_name text, appointment_date date, appointment_time time, observations text, strengths text, concerns text, recommendation text, status text, decision_reason text, decided_at timestamptz, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select r.id, r.appointment_id, r.family_id, r.psychologist_id, p.full_name, a.appointment_date, a.appointment_time,
    r.observations, r.strengths, r.concerns, r.recommendation, r.status, r.decision_reason, r.decided_at, r.created_at
  from public.family_psych_reports r
  join public.profiles p on p.id = r.family_id
  join public.family_appointments a on a.id = r.appointment_id
  where public.is_pathhome_institution()
  order by (r.status = 'pendiente') desc, r.updated_at desc;
$$;

create or replace function public.institution_decide_psych_report(target_report_id uuid, new_status text, decision_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare report_row public.family_psych_reports%rowtype; reset_latest boolean;
begin
  if not public.is_pathhome_institution() then raise exception 'Solo una institución verificada puede decidir sobre los informes.' using errcode = '42501'; end if;
  if new_status not in ('aceptada','rechazada') then raise exception 'La decisión no es válida.' using errcode = '22023'; end if;
  if new_status = 'rechazada' and coalesce(trim(decision_note),'') = '' then raise exception 'Explica el motivo del rechazo para informar a la familia.' using errcode = '22023'; end if;
  select * into report_row from public.family_psych_reports r where r.id = target_report_id and r.status = 'pendiente' for update;
  if not found then raise exception 'El informe ya fue revisado o no está disponible.' using errcode = 'P0002'; end if;
  update public.family_psych_reports set status = new_status,
    decision_reason = case when new_status = 'rechazada' then trim(decision_note) else null end,
    decided_by = auth.uid(), decided_at = now(), updated_at = now()
  where id = target_report_id;
  insert into public.family_notifications (family_id, related_family_id, category, title, message)
  values (report_row.family_id, report_row.family_id, 'sistema',
    case when new_status = 'aceptada' then 'Familia aceptada para el catálogo' else 'Decisión sobre tu evaluación' end,
    case when new_status = 'aceptada' then 'La institución aceptó el informe psicológico. Ya puedes acceder al catálogo desde Mi progreso.'
      else 'La institución decidió que todavía no puedes pasar al catálogo. Motivo: ' || trim(decision_note) end);
  if new_status = 'rechazada' then
    insert into public.family_notifications (family_id, related_family_id, category, title, message)
    values (report_row.psychologist_id, report_row.family_id, 'sistema', 'Familia no aceptada para el catálogo',
      'La institución revisó el informe de esta familia y decidió que todavía no está apta. Motivo: ' || trim(decision_note) || '. Puedes programar una nueva cita de seguimiento.');
  end if;
end;
$$;

create or replace function public.psychologist_update_family_report(
  target_report_id uuid, report_observations text, report_strengths text,
  report_concerns text, report_recommendation text
)
returns void language plpgsql security definer set search_path = '' as $$
declare report_row public.family_psych_reports%rowtype;
begin
  select * into report_row from public.family_psych_reports r
  where r.id = target_report_id and r.psychologist_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional')
  for update;
  if not found then raise exception 'No se encontró un informe creado por tu cuenta.' using errcode = 'P0002'; end if;
  if report_row.status <> 'pendiente' then raise exception 'Este informe ya fue revisado por la institución y no se puede editar.' using errcode = '55000'; end if;
  if coalesce(trim(report_observations),'') = '' or coalesce(trim(report_strengths),'') = '' or coalesce(trim(report_concerns),'') = '' or coalesce(trim(report_recommendation),'') = '' then
    raise exception 'Completa las observaciones, fortalezas, aspectos por atender y recomendación.' using errcode = '22023';
  end if;
  update public.family_psych_reports set observations = trim(report_observations), strengths = trim(report_strengths),
    concerns = trim(report_concerns), recommendation = trim(report_recommendation), status = 'pendiente',
    decision_reason = null, decided_by = null, decided_at = null, updated_at = now()
  where id = target_report_id;
  insert into public.family_notifications (family_id, related_family_id, category, title, message)
  values (report_row.family_id, report_row.family_id, 'sistema', 'Informe psicológico actualizado',
    'El psicólogo actualizó tu informe. La institución debe revisar la versión nueva antes de confirmar el resultado.');
end;
$$;

create or replace function public.psychologist_delete_family_report(target_report_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare report_row public.family_psych_reports%rowtype; reset_latest boolean;
begin
  select * into report_row from public.family_psych_reports r
  where r.id = target_report_id and r.psychologist_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'profesional')
  for update;
  if not found then raise exception 'No se encontró un informe creado por tu cuenta.' using errcode = 'P0002'; end if;
  select not exists (
    select 1 from public.family_psych_reports newer
    where newer.family_id = report_row.family_id and newer.id <> report_row.id and newer.updated_at > report_row.updated_at
  ) into reset_latest;
  if reset_latest then
    insert into public.family_psych_report_resets (family_id, updated_at)
    values (report_row.family_id, now())
    on conflict (family_id) do update set updated_at = excluded.updated_at;
  end if;
  delete from public.family_psych_reports where id = target_report_id;
  insert into public.family_notifications (family_id, related_family_id, category, title, message)
  values (report_row.family_id, report_row.family_id, 'sistema', 'Informe psicológico retirado',
    case when reset_latest then 'El psicólogo retiró el informe más reciente. El resultado queda pendiente hasta que se envíe una nueva versión.'
      else 'El psicólogo retiró una versión anterior del informe. El resultado vigente no cambia.' end);
end;
$$;

create or replace function public.family_latest_report_outcome()
returns table(status text, reason text, decided_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare latest_status text; latest_reason text; latest_decision timestamptz; latest_updated timestamptz; reset_at timestamptz;
begin
  select resets.updated_at into reset_at from public.family_psych_report_resets resets where resets.family_id = auth.uid();
  select r.status, r.decision_reason, r.decided_at, r.updated_at
    into latest_status, latest_reason, latest_decision, latest_updated
  from public.family_psych_reports r where r.family_id = auth.uid() order by r.updated_at desc limit 1;
  if reset_at is not null and (latest_updated is null or reset_at >= latest_updated) then
    return query select 'pendiente'::text, null::text, null::timestamptz;
  elsif latest_updated is not null then
    return query select latest_status, latest_reason, latest_decision;
  end if;
end;
$$;

revoke all on function public.psychologist_confirm_family_attendance(uuid) from public, anon;
revoke all on function public.psychologist_submit_family_report(uuid,text,text,text,text) from public, anon;
revoke all on function public.psychologist_list_family_reports() from public, anon;
revoke all on function public.psychologist_update_family_report(uuid,text,text,text,text) from public, anon;
revoke all on function public.psychologist_delete_family_report(uuid) from public, anon;
revoke all on function public.institution_list_psych_reports() from public, anon;
revoke all on function public.institution_decide_psych_report(uuid,text,text) from public, anon;
revoke all on function public.family_latest_report_outcome() from public, anon;
grant execute on function public.psychologist_confirm_family_attendance(uuid) to authenticated;
grant execute on function public.psychologist_submit_family_report(uuid,text,text,text,text) to authenticated;
grant execute on function public.psychologist_list_family_reports() to authenticated;
grant execute on function public.psychologist_update_family_report(uuid,text,text,text,text) to authenticated;
grant execute on function public.psychologist_delete_family_report(uuid) to authenticated;
grant execute on function public.institution_list_psych_reports() to authenticated;
grant execute on function public.institution_decide_psych_report(uuid,text,text) to authenticated;
grant execute on function public.family_latest_report_outcome() to authenticated;

-- Aclara que la revisión del expediente documental la realiza la institución.
create or replace function public.notify_family_case_review()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status not in ('aprobada', 'rechazada')
    or (tg_op = 'UPDATE' and old.status is not distinct from new.status) then return new; end if;
  insert into public.family_notifications (family_id, category, title, message)
  values (new.family_id, 'sistema',
    case when new.status = 'aprobada' then 'Familia aceptada' else 'Revisión del expediente' end,
    case when new.status = 'aprobada' then 'La institución aceptó tu expediente. El psicólogo podrá agendar una cita.'
      else 'La institución revisó tu expediente. Consulta tus documentos para ver qué debes actualizar.' end);
  if new.status = 'aprobada' then
    insert into public.family_notifications (family_id, related_family_id, category, title, message)
    select professional.id, new.family_id, 'sistema', 'Familia lista para evaluación',
      'La institución aceptó el expediente de ' || family.full_name || '. Puedes agendarle una cita.'
    from public.profiles professional cross join public.profiles family
    where professional.account_type = 'profesional' and family.id = new.family_id;
  end if;
  return new;
end;
$$;
revoke all on function public.notify_family_case_review() from public, anon, authenticated;


-- ============================================================================
-- Archivo fuente: institution_notifications.sql
-- ============================================================================

-- Notificaciones institucionales persistentes.
-- Ejecutar después de family_cases.sql, institution_family_review.sql y family_psychological_reports.sql.

create table if not exists public.institution_notifications (
  id uuid primary key default gen_random_uuid(),
  institution_id uuid not null references public.profiles(id) on delete cascade,
  related_family_id uuid references public.profiles(id) on delete set null,
  category text not null check (category in ('documento', 'informe', 'sistema')),
  title text not null,
  message text not null,
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create index if not exists institution_notifications_owner_created_idx
  on public.institution_notifications (institution_id, created_at desc);

alter table public.institution_notifications enable row level security;
revoke all on public.institution_notifications from anon, authenticated;
grant select, update (read_at) on public.institution_notifications to authenticated;

drop policy if exists "Institutions read own notifications" on public.institution_notifications;
create policy "Institutions read own notifications"
  on public.institution_notifications for select to authenticated
  using (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()));

drop policy if exists "Institutions mark own notifications read" on public.institution_notifications;
create policy "Institutions mark own notifications read"
  on public.institution_notifications for update to authenticated
  using (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()))
  with check (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()));

create or replace function public.notify_institutions_of_family_document()
returns trigger language plpgsql security definer set search_path = '' as $$
declare family_name text;
begin
  if tg_op = 'UPDATE'
    and old.name is not distinct from new.name
    and old.document_type is not distinct from new.document_type
    and old.storage_path is not distinct from new.storage_path then
    return new;
  end if;
  select p.full_name into family_name from public.profiles p where p.id = new.family_id;
  insert into public.institution_notifications (institution_id, related_family_id, category, title, message)
  select v.user_id, new.family_id, 'documento', case when tg_op = 'INSERT' then 'Nueva solicitud familiar' else 'Documento familiar actualizado' end,
    coalesce(family_name, 'Una familia') || case when tg_op = 'INSERT' then ' envió el documento "' else ' actualizó el documento "' end || new.document_type || '" para revisión.'
  from public.verification_requests v
  join public.profiles institution on institution.id = v.user_id and institution.account_type = 'institucion'
  where v.account_type = 'institucion' and v.status = 'aprobada';
  return new;
end;
$$;
revoke all on function public.notify_institutions_of_family_document() from public, anon, authenticated;
drop trigger if exists institution_family_document_notification on public.family_documents;
create trigger institution_family_document_notification
  after insert or update of name, document_type, storage_path on public.family_documents
  for each row execute function public.notify_institutions_of_family_document();

create or replace function public.notify_institutions_of_psych_report()
returns trigger language plpgsql security definer set search_path = '' as $$
declare family_name text; notification_title text;
begin
  if tg_op = 'UPDATE'
    and old.observations is not distinct from new.observations
    and old.strengths is not distinct from new.strengths
    and old.concerns is not distinct from new.concerns
    and old.recommendation is not distinct from new.recommendation then
    return new;
  end if;
  select p.full_name into family_name from public.profiles p where p.id = new.family_id;
  notification_title := case when tg_op = 'INSERT' then 'Nuevo informe psicológico' else 'Informe psicológico actualizado' end;
  insert into public.institution_notifications (institution_id, related_family_id, category, title, message)
  select v.user_id, new.family_id, 'informe', notification_title,
    'El psicólogo ' || case when tg_op = 'INSERT' then 'envió' else 'actualizó' end || ' el informe de ' || coalesce(family_name, 'una familia') || '. Ya puedes revisarlo y decidir.'
  from public.verification_requests v
  join public.profiles institution on institution.id = v.user_id and institution.account_type = 'institucion'
  where v.account_type = 'institucion' and v.status = 'aprobada';
  return new;
end;
$$;
revoke all on function public.notify_institutions_of_psych_report() from public, anon, authenticated;
drop trigger if exists institution_psych_report_notification on public.family_psych_reports;
create trigger institution_psych_report_notification
  after insert or update of observations, strengths, concerns, recommendation on public.family_psych_reports
  for each row execute function public.notify_institutions_of_psych_report();

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'institution_notifications'
     ) then
    alter publication supabase_realtime add table public.institution_notifications;
  end if;
end;
$$;


-- ============================================================================
-- Archivo fuente: institution_children.sql
-- ============================================================================

-- Perfiles y fotos registrados por instituciones; ejecutar después de
-- institution_family_review.sql.
create table if not exists public.institution_children (
  id uuid primary key default gen_random_uuid(),
  institution_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(trim(name)) >= 2),
  age integer not null check (age between 0 and 17),
  gender text not null check (gender in ('Niño', 'Niña')),
  institution_name text not null,
  summary text,
  characteristics text[] not null default '{}',
  interests text[] not null default '{}',
  photo_path text,
  created_at timestamptz not null default now()
);

alter table public.institution_children add column if not exists photo_path text;

alter table public.institution_children enable row level security;
grant select, insert, update, delete on public.institution_children to authenticated;

drop policy if exists "Verified institutions read own child profiles" on public.institution_children;
create policy "Verified institutions read own child profiles"
  on public.institution_children for select to authenticated
  using (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()));

drop policy if exists "Verified institutions create own child profiles" on public.institution_children;
create policy "Verified institutions create own child profiles"
  on public.institution_children for insert to authenticated
  with check (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()));

drop policy if exists "Verified institutions update own child profiles" on public.institution_children;
create policy "Verified institutions update own child profiles"
  on public.institution_children for update to authenticated
  using (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()))
  with check (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()));

drop policy if exists "Verified institutions delete own child profiles" on public.institution_children;
create policy "Verified institutions delete own child profiles"
  on public.institution_children for delete to authenticated
  using (institution_id = (select auth.uid()) and (select public.is_pathhome_institution()));

create index if not exists institution_children_institution_created_idx
  on public.institution_children (institution_id, created_at desc);

-- Bucket privado para fotografías de perfiles; el primer segmento de cada ruta es el ID institucional.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('institution-child-photos', 'institution-child-photos', false, 5242880, array['image/jpeg', 'image/png'])
on conflict (id) do update set public = false, file_size_limit = 5242880, allowed_mime_types = array['image/jpeg', 'image/png'];

drop policy if exists "Verified institutions read own child photos" on storage.objects;
create policy "Verified institutions read own child photos"
  on storage.objects for select to authenticated
  using (bucket_id = 'institution-child-photos' and (storage.foldername(name))[1] = (select auth.uid())::text and (select public.is_pathhome_institution()));

drop policy if exists "Verified institutions upload own child photos" on storage.objects;
create policy "Verified institutions upload own child photos"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'institution-child-photos' and (storage.foldername(name))[1] = (select auth.uid())::text and (select public.is_pathhome_institution()));

drop policy if exists "Verified institutions delete own child photos" on storage.objects;
create policy "Verified institutions delete own child photos"
  on storage.objects for delete to authenticated
  using (bucket_id = 'institution-child-photos' and (storage.foldername(name))[1] = (select auth.uid())::text and (select public.is_pathhome_institution()));

-- Catálogo: requiere documentos aprobados y una evaluación psicológica aceptada.
create or replace function public.family_can_access_child_catalog()
returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare latest_status text; latest_updated timestamptz; reset_at timestamptz;
begin
  if not exists (select 1 from public.profiles p where p.id = auth.uid() and p.account_type = 'familia') then
    return false;
  end if;
  if not exists (select 1 from public.family_cases c where c.family_id = auth.uid() and c.status = 'aprobada') then return false; end if;
  if pg_catalog.to_regclass('public.family_psych_reports') is null then return false; end if;
  execute 'select r.status, r.updated_at from public.family_psych_reports r where r.family_id = $1 order by r.updated_at desc limit 1'
    into latest_status, latest_updated using auth.uid();
  if latest_updated is null then return false; end if;
  if pg_catalog.to_regclass('public.family_psych_report_resets') is not null then
    execute 'select x.updated_at from public.family_psych_report_resets x where x.family_id = $1'
      into reset_at using auth.uid();
  end if;
  if reset_at is not null and (latest_updated is null or reset_at >= latest_updated) then return false; end if;
  return latest_status = 'aceptada';
end;
$$;
revoke all on function public.family_can_access_child_catalog() from public, anon;
grant execute on function public.family_can_access_child_catalog() to authenticated;

create or replace function public.family_list_catalog_children()
returns table(id uuid, name text, age integer, gender text, institution_name text, summary text,
  characteristics text[], interests text[], photo_path text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.family_can_access_child_catalog() then
    raise exception 'El catálogo solo está disponible para familias aprobadas.' using errcode = '42501';
  end if;
  return query
    select c.id, c.name, c.age, c.gender, c.institution_name, c.summary, c.characteristics, c.interests, c.photo_path
    from public.institution_children c
    where not exists(select 1 from public.child_interest_cases x where x.child_id=c.id)
    order by c.created_at desc;
end;
$$;
revoke all on function public.family_list_catalog_children() from public, anon;
grant execute on function public.family_list_catalog_children() to authenticated;

drop policy if exists "Approved families read child catalog photos" on storage.objects;
create policy "Approved families read child catalog photos"
  on storage.objects for select to authenticated
  using (bucket_id = 'institution-child-photos' and (select public.family_can_access_child_catalog()));

-- Habilita actualizaciones en vivo para las listas institucionales.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'institution_children'
    ) then
    execute 'alter publication supabase_realtime add table public.institution_children';
  end if;
end;
$$;


-- ============================================================================
-- Archivo fuente: child_interest_workflow.sql
-- ============================================================================

-- Flujo privado de interés, asignación profesional, visitas, informes y entrega.
-- Ejecutar después de family_cases.sql, institution_children.sql, family_notifications.sql,
-- institution_notifications.sql y family_psychological_reports.sql.

create or replace function public.is_pathhome_psychologist()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles p join public.verification_requests v on v.user_id = p.id
    where p.id = auth.uid() and p.account_type = 'profesional' and v.account_type = 'profesional' and v.status = 'aprobada'
  );
$$;
revoke all on function public.is_pathhome_psychologist() from public,anon;
grant execute on function public.is_pathhome_psychologist() to authenticated;

create table if not exists public.child_interest_cases (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references public.institution_children(id) on delete restrict,
  institution_id uuid not null references auth.users(id) on delete restrict,
  family_id uuid not null references public.profiles(id) on delete restrict,
  psychologist_id uuid references public.profiles(id) on delete restrict,
  status text not null default 'interes_recibido' check (status in (
    'interes_recibido','cita_inicial_programada','informe_visita_pendiente','informe_visita_revision','informe_visita_corregir',
    'visita_hogar_disponible','cita_hogar_programada','evaluacion_hogar_pendiente','evaluacion_hogar_revision',
    'evaluacion_hogar_no_favorable','entrega_disponible','cita_entrega_programada','entrega_confirmada','finalizado'
  )),
  institution_decision text check (institution_decision in ('favorable','no_favorable')),
  institution_observations text,
  delivery_confirmed_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (child_id, institution_id, family_id)
);
create unique index if not exists institution_children_id_owner_uidx on public.institution_children(id,institution_id);
create unique index if not exists child_interest_case_id_owner_uidx on public.child_interest_cases(id,institution_id);
do $$ begin
  if not exists(select 1 from pg_constraint where conname='child_interest_cases_child_owner_fk') then
    alter table public.child_interest_cases add constraint child_interest_cases_child_owner_fk foreign key(child_id,institution_id) references public.institution_children(id,institution_id) on delete restrict;
  end if;
end $$;
create unique index if not exists child_interest_one_active_psychologist_idx
  on public.child_interest_cases(psychologist_id) where psychologist_id is not null and status <> 'finalizado';
create index if not exists child_interest_institution_status_idx on public.child_interest_cases(institution_id,status,created_at desc);
create index if not exists child_interest_family_idx on public.child_interest_cases(family_id,created_at desc);
create index if not exists child_interest_psychologist_idx on public.child_interest_cases(psychologist_id,status,created_at desc);
alter table public.child_interest_cases enable row level security;
revoke all on public.child_interest_cases from anon, authenticated;
grant select on public.child_interest_cases to authenticated;
drop policy if exists "Family reads own child interest cases" on public.child_interest_cases;
create policy "Family reads own child interest cases" on public.child_interest_cases for select to authenticated using (family_id = auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_type='familia'));
drop policy if exists "Responsible institution reads child interest cases" on public.child_interest_cases;
create policy "Responsible institution reads child interest cases" on public.child_interest_cases for select to authenticated using (institution_id = auth.uid() and public.is_pathhome_institution());
drop policy if exists "Assigned psychologist reads child interest cases" on public.child_interest_cases;
create policy "Assigned psychologist reads child interest cases" on public.child_interest_cases for select to authenticated using (psychologist_id = auth.uid() and public.is_pathhome_psychologist());
drop policy if exists "Verified psychologists read available child cases" on public.child_interest_cases;
create policy "Verified psychologists read available child cases" on public.child_interest_cases for select to authenticated using (psychologist_id is null and public.is_pathhome_psychologist());

alter table public.family_appointments alter column psychologist_id drop not null;
alter table public.family_appointments add column if not exists child_interest_case_id uuid references public.child_interest_cases(id) on delete cascade;
alter table public.family_appointments add column if not exists institution_id uuid references auth.users(id) on delete restrict;
alter table public.family_appointments add column if not exists appointment_type text not null default 'psicologica';
alter table public.family_appointments add column if not exists organizer_id uuid references public.profiles(id);
alter table public.family_appointments add column if not exists attended_at timestamptz;
alter table public.family_appointments drop constraint if exists family_appointments_appointment_type_check;
alter table public.family_appointments add constraint family_appointments_appointment_type_check check (appointment_type in ('psicologica','visita_inicial','visita_hogar','entrega'));
create unique index if not exists child_interest_one_appointment_per_stage_idx on public.family_appointments(child_interest_case_id,appointment_type) where child_interest_case_id is not null;
create unique index if not exists family_appointments_id_case_uidx on public.family_appointments(id,child_interest_case_id);
do $$ begin
  if not exists(select 1 from pg_constraint where conname='family_appointments_case_owner_fk') then
    alter table public.family_appointments add constraint family_appointments_case_owner_fk foreign key(child_interest_case_id,institution_id) references public.child_interest_cases(id,institution_id) match full on delete cascade;
  end if;
end $$;

drop policy if exists "Psychologists schedule approved families" on public.family_appointments;
create policy "Psychologists schedule approved families" on public.family_appointments for insert to authenticated
  with check (child_interest_case_id is null and psychologist_id=auth.uid()
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_type='profesional')
    and exists(select 1 from public.family_cases c where c.family_id=family_appointments.family_id and c.status='aprobada'));
drop policy if exists "Psychologists update their scheduled appointments" on public.family_appointments;
create policy "Psychologists update their scheduled appointments" on public.family_appointments for update to authenticated
  using (psychologist_id=auth.uid() and child_interest_case_id is null)
  with check (psychologist_id=auth.uid() and child_interest_case_id is null
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_type='profesional')
    and exists(select 1 from public.family_cases c where c.family_id=family_appointments.family_id and c.status='aprobada'));
drop policy if exists "Psychologists delete their scheduled appointments" on public.family_appointments;
create policy "Psychologists delete their scheduled appointments" on public.family_appointments for delete to authenticated
  using (psychologist_id=auth.uid() and child_interest_case_id is null);

create or replace function public.protect_child_case_appointment()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.child_interest_case_id is not null and current_setting('pathhome.child_case_write',true) is distinct from 'on' then
    raise exception 'Las citas del proceso solo pueden cambiarse desde su flujo autorizado.' using errcode='42501';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end; $$;
revoke all on function public.protect_child_case_appointment() from public,anon,authenticated;
drop trigger if exists protect_child_case_appointment_update on public.family_appointments;
drop trigger if exists protect_child_case_appointment_delete on public.family_appointments;
create trigger protect_child_case_appointment_update before update on public.family_appointments for each row execute function public.protect_child_case_appointment();
create trigger protect_child_case_appointment_delete before delete on public.family_appointments for each row execute function public.protect_child_case_appointment();

create table if not exists public.child_case_reports (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references public.child_interest_cases(id) on delete cascade,
  appointment_id uuid not null references public.family_appointments(id) on delete cascade,
  author_id uuid not null references public.profiles(id),
  report_type text not null check (report_type in ('visita_inicial','evaluacion_hogar')),
  observations text not null,
  strengths text not null default '',
  concerns text not null default '',
  recommendation text not null,
  status text not null default 'pendiente_revision' check (status in ('pendiente_revision','rechazado','aprobado','favorable','no_favorable')),
  decision_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
do $$ begin
  if not exists(select 1 from pg_constraint where conname='child_case_reports_appointment_case_fk') then
    alter table public.child_case_reports add constraint child_case_reports_appointment_case_fk foreign key(appointment_id,case_id) references public.family_appointments(id,child_interest_case_id) on delete cascade;
  end if;
end $$;
alter table public.child_case_reports enable row level security;
revoke all on public.child_case_reports from anon, authenticated;
grant select on public.child_case_reports to authenticated;
drop policy if exists "Case participants read reports" on public.child_case_reports;
create policy "Case participants read reports" on public.child_case_reports for select to authenticated using (
 exists (select 1 from public.child_interest_cases c where c.id=case_id and (
   (c.family_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_type='familia'))
   or (c.institution_id=auth.uid() and public.is_pathhome_institution())
   or (c.psychologist_id=auth.uid() and public.is_pathhome_psychologist())
 ))
);

create table if not exists public.child_case_decisions (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references public.child_interest_cases(id) on delete cascade,
  report_id uuid not null references public.child_case_reports(id) on delete restrict,
  institution_id uuid not null references auth.users(id) on delete restrict,
  decision text not null check (decision in ('favorable','no_favorable')),
  observations text,
  created_at timestamptz not null default now()
);
alter table public.child_case_decisions enable row level security;
revoke all on public.child_case_decisions from anon,authenticated;
grant select on public.child_case_decisions to authenticated;
drop policy if exists "Case participants read institutional decisions" on public.child_case_decisions;
create policy "Case participants read institutional decisions" on public.child_case_decisions for select to authenticated using (
  (institution_id=auth.uid() and public.is_pathhome_institution())
  or exists(select 1 from public.child_interest_cases c where c.id=case_id and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist())
);

drop function if exists public.psychologist_list_family_appointments();
create function public.psychologist_list_family_appointments()
returns table(id uuid,family_id uuid,psychologist_id uuid,title text,appointment_date date,appointment_time time,note text,created_at timestamptz,family_name text,attended_at timestamptz,child_interest_case_id uuid,appointment_type text)
language sql stable security definer set search_path = '' as $$
  select a.id,a.family_id,a.psychologist_id,a.title,a.appointment_date,a.appointment_time,a.note,a.created_at,p.full_name,a.attended_at,a.child_interest_case_id,a.appointment_type
  from public.family_appointments a join public.profiles p on p.id=a.family_id
  where a.psychologist_id=auth.uid() and public.is_pathhome_psychologist()
  order by a.appointment_date,a.appointment_time;
$$;
revoke all on function public.psychologist_list_family_appointments() from public,anon;
grant execute on function public.psychologist_list_family_appointments() to authenticated;

create or replace function public.block_legacy_report_for_child_case()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists(select 1 from public.family_appointments a where a.id=new.appointment_id and a.child_interest_case_id is not null) then
    raise exception 'Usa el informe de la etapa del proceso de vinculación.' using errcode='42501';
  end if;
  return new;
end; $$;
revoke all on function public.block_legacy_report_for_child_case() from public,anon,authenticated;
do $$ begin
 if pg_catalog.to_regclass('public.family_psych_reports') is not null then
   execute 'drop trigger if exists block_legacy_report_for_child_case on public.family_psych_reports';
   execute 'create trigger block_legacy_report_for_child_case before insert or update on public.family_psych_reports for each row execute function public.block_legacy_report_for_child_case()';
 end if;
end $$;

-- La notificación histórica de citas suponía que toda cita tenía psicólogo.
-- El nuevo flujo permite que la institución agende la primera cita.
create or replace function public.notify_family_appointment_change()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    insert into public.family_notifications(family_id,category,title,message) values(old.family_id,'cita','Cita cancelada','La cita "'||old.title||'" del '||to_char(old.appointment_date,'DD/MM/YYYY')||' fue cancelada.');
    if old.psychologist_id is not null then insert into public.family_notifications(family_id,category,title,message) values(old.psychologist_id,'cita','Cita cancelada','Una cita de tu agenda fue cancelada.'); end if;
    return old;
  end if;
  if tg_op='UPDATE' and old.title is not distinct from new.title and old.appointment_date is not distinct from new.appointment_date and old.appointment_time is not distinct from new.appointment_time and old.note is not distinct from new.note then return new; end if;
  insert into public.family_notifications(family_id,category,title,message) values(new.family_id,'cita',case when tg_op='INSERT' then 'Nueva cita agendada' else 'Cita actualizada' end,'"'||new.title||'" está programada para el '||to_char(new.appointment_date,'DD/MM/YYYY')||' a las '||left(new.appointment_time::text,5)||'.');
  if new.psychologist_id is not null then insert into public.family_notifications(family_id,category,title,message) values(new.psychologist_id,'cita',case when tg_op='INSERT' then 'Cita agendada' else 'Cita actualizada' end,'Tu agenda fue actualizada.'); end if;
  return new;
end; $$;

-- RPCs run as the database owner and enforce actor, ownership and stage on every write.
create or replace function public.family_express_child_interest(target_child_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare child_row public.institution_children%rowtype; new_case uuid;
begin
  if not public.family_can_access_child_catalog() then raise exception 'Tu familia aún no tiene acceso al catálogo.' using errcode='42501'; end if;
  select * into child_row from public.institution_children where id=target_child_id for update;
  if not found then raise exception 'El perfil ya no está disponible.'; end if;
  if exists(select 1 from public.child_interest_cases where child_id=child_row.id) then
    raise exception 'Este niño ya fue seleccionado por otra familia y no está disponible.' using errcode='23505';
  end if;
  insert into public.child_interest_cases(child_id,institution_id,family_id)
  values(child_row.id,child_row.institution_id,auth.uid()) returning id into new_case;
  insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
  select child_row.institution_id,auth.uid(),'informe','Nuevo interés familiar',
    (select full_name from public.profiles where id=auth.uid()) || ' expresó interés en ' || child_row.name || '.';
  return new_case;
end; $$;

create or replace function public.child_case_list(target_role text default 'auto')
returns table(id uuid,child_id uuid,child_name text,child_age integer,family_id uuid,family_name text,institution_id uuid,
  psychologist_id uuid,status text,institution_decision text,institution_observations text,created_at timestamptz,
  appointment_id uuid,appointment_type text,appointment_date date,appointment_time time,appointment_note text,attended_at timestamptz,
  report_id uuid,report_type text,report_status text,report_observations text,report_strengths text,report_concerns text,report_recommendation text,report_reason text)
language plpgsql stable security definer set search_path = '' as $$
declare actor_type text;
begin
  select p.account_type into actor_type from public.profiles p where p.id=auth.uid();
  return query select c.id,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else ch.id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then '[Caso asignado]' else ch.name end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else ch.age end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.family_id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then 'Psicólogo asignado' else f.full_name end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.institution_id end,
    c.psychologist_id,c.status,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.institution_decision end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.institution_observations end,c.created_at,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_type end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_date end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_time end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.note end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.attended_at end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.report_type end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.status end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.observations end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.strengths end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.concerns end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.recommendation end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.decision_reason end
  from public.child_interest_cases c join public.institution_children ch on ch.id=c.child_id join public.profiles f on f.id=c.family_id
  left join lateral (select x.* from public.family_appointments x where x.child_interest_case_id=c.id order by x.created_at desc limit 1) a on true
  left join lateral (select x.* from public.child_case_reports x where x.case_id=c.id order by x.created_at desc limit 1) r on true
  where (actor_type='institucion' and c.institution_id=auth.uid() and public.is_pathhome_institution())
    or (actor_type='familia' and c.family_id=auth.uid())
    or (actor_type='profesional' and public.is_pathhome_psychologist());
end; $$;

create or replace function public.psychologist_claim_child_case(target_case_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare f_id uuid; pending_report boolean;
begin
  if not public.is_pathhome_psychologist() then raise exception 'Solo un psicólogo validado puede tomar casos.' using errcode='42501'; end if;
  if exists(select 1 from public.child_interest_cases where psychologist_id=auth.uid() and status<>'finalizado') then raise exception 'Primero debes finalizar tu caso activo.' using errcode='23514'; end if;
  update public.child_interest_cases set psychologist_id=auth.uid(),updated_at=now()
    where id=target_case_id and psychologist_id is null and status<>'finalizado';
  if not found then raise exception 'El caso ya fue asignado o no está disponible.'; end if;
  perform set_config('pathhome.child_case_write','on',true);
  update public.family_appointments set psychologist_id=auth.uid()
    where child_interest_case_id=target_case_id and appointment_type='visita_inicial' and psychologist_id is null;
  select family_id into f_id from public.child_interest_cases where id=target_case_id;
  select exists(select 1 from public.child_case_reports where case_id=target_case_id and report_type='visita_inicial' and status='pendiente_revision') into pending_report;
  if pending_report then insert into public.family_notifications(family_id,related_family_id,category,title,message) values(auth.uid(),f_id,'sistema','Informe institucional pendiente de revisión','La institución ya envió el informe de la visita inicial para tu caso.'); end if;
exception when unique_violation then raise exception 'Primero debes finalizar tu caso activo.' using errcode='23514';
end; $$;

create or replace function public.child_case_schedule_appointment(target_case_id uuid, appointment_kind text, target_date date, target_time time, appointment_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; result_id uuid; expected_status text;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;
  if not ((appointment_kind='visita_inicial' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status in ('interes_recibido','cita_inicial_programada'))
    or (appointment_kind='visita_hogar' and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() and c.status='visita_hogar_disponible')
    or (appointment_kind='entrega' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status='entrega_disponible')) then raise exception 'No tienes permiso para agendar esta cita en la etapa actual.' using errcode='42501'; end if;
  if target_date + target_time <= (now() at time zone 'America/Santo_Domingo') then raise exception 'La hora seleccionada ya pasó. Elige una hora futura.' using errcode='22007'; end if;
  insert into public.family_appointments(family_id,psychologist_id,institution_id,organizer_id,child_interest_case_id,appointment_type,title,appointment_date,appointment_time,note)
  values(c.family_id,c.psychologist_id,c.institution_id,auth.uid(),c.id,appointment_kind,
    case appointment_kind when 'visita_inicial' then 'Visita inicial en la institución' when 'visita_hogar' then 'Visita al hogar' else 'Coordinación de entrega' end,target_date,target_time,appointment_note)
  returning id into result_id;
  expected_status := case appointment_kind when 'visita_inicial' then 'cita_inicial_programada' when 'visita_hogar' then 'cita_hogar_programada' else 'cita_entrega_programada' end;
  update public.child_interest_cases set status=expected_status,updated_at=now() where id=c.id;
  if appointment_kind='visita_hogar' then
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message) values(c.institution_id,c.family_id,'informe','Visita al hogar agendada','El psicólogo responsable programó la visita al hogar.');
  end if;
  return result_id;
end; $$;

create or replace function public.child_case_confirm_appointment(target_appointment_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.family_appointments%rowtype; c public.child_interest_cases%rowtype;
begin
  select * into a from public.family_appointments where id=target_appointment_id and child_interest_case_id is not null;
  if not found then raise exception 'Cita no encontrada.'; end if;
  select * into c from public.child_interest_cases where id=a.child_interest_case_id for update;
  if a.appointment_date > current_date then raise exception 'La asistencia solo se confirma el día de la cita o después.'; end if;
  perform set_config('pathhome.child_case_write','on',true);
  if a.appointment_type='visita_inicial' and c.institution_id=auth.uid() and public.is_pathhome_institution() then
    update public.family_appointments set attended_at=now() where id=a.id;
    update public.child_interest_cases set status='informe_visita_pendiente',updated_at=now() where id=c.id;
  elsif a.appointment_type='visita_hogar' and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() then
    update public.family_appointments set attended_at=now() where id=a.id;
    update public.child_interest_cases set status='evaluacion_hogar_pendiente',updated_at=now() where id=c.id;
  elsif a.appointment_type='entrega' and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() then
    update public.family_appointments set attended_at=now() where id=a.id;
    update public.child_interest_cases set status='entrega_confirmada',delivery_confirmed_at=now(),updated_at=now() where id=c.id;
    insert into public.family_notifications(family_id,related_family_id,category,title,message) values(c.family_id,c.family_id,'sistema','Entrega confirmada','El psicólogo confirmó la entrega. El caso se cerrará después de completar el registro final.');
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message) values(c.institution_id,c.family_id,'sistema','Entrega confirmada','El psicólogo confirmó la entrega; el caso sigue activo hasta el cierre final.');
  else raise exception 'No puedes confirmar esta cita.' using errcode='42501'; end if;
end; $$;

create or replace function public.child_case_submit_report(target_case_id uuid, observations text, strengths text, concerns text, recommendation text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; a public.family_appointments%rowtype; kind text; report_uuid uuid;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;
  if c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status in ('informe_visita_pendiente','informe_visita_corregir') then kind:='visita_inicial';
  elsif c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() and c.status='evaluacion_hogar_pendiente' then kind:='evaluacion_hogar';
  else raise exception 'No puedes enviar un informe en la etapa actual.' using errcode='42501'; end if;
  if nullif(trim(coalesce(observations,'')),'') is null or nullif(trim(coalesce(recommendation,'')),'') is null then raise exception 'Completa las observaciones y la recomendación.'; end if;
  select * into a from public.family_appointments
    where child_interest_case_id=c.id
      and appointment_type=case kind when 'visita_inicial' then 'visita_inicial' when 'evaluacion_hogar' then 'visita_hogar' end
    order by created_at desc limit 1;
  if not found then raise exception 'No se encontró la cita de esta etapa.'; end if;
  insert into public.child_case_reports(case_id,appointment_id,author_id,report_type,observations,strengths,concerns,recommendation)
  values(c.id,a.id,auth.uid(),kind,trim(observations),trim(coalesce(strengths,'')),trim(coalesce(concerns,'')),trim(recommendation)) returning id into report_uuid;
  update public.child_interest_cases set status=case kind when 'visita_inicial' then 'informe_visita_revision' else 'evaluacion_hogar_revision' end,updated_at=now() where id=c.id;
  if kind='visita_inicial' then
    if c.psychologist_id is not null then insert into public.family_notifications(family_id,related_family_id,category,title,message) values(c.psychologist_id,c.family_id,'sistema','Informe institucional disponible','La institución envió el informe de la visita inicial para tu revisión.'); end if;
  else
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message) values(c.institution_id,c.family_id,'informe','Evaluación del hogar recibida','El psicólogo responsable envió la evaluación del hogar.');
  end if;
  return report_uuid;
end; $$;

create or replace function public.psychologist_decide_institution_visit_report(target_report_id uuid, approve boolean, decision_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.child_case_reports%rowtype; c public.child_interest_cases%rowtype;
begin
  select * into r from public.child_case_reports where id=target_report_id and report_type='visita_inicial';
  if not found then raise exception 'Informe no encontrado.'; end if;
  select * into c from public.child_interest_cases where id=r.case_id for update;
  if c.psychologist_id<>auth.uid() or not public.is_pathhome_psychologist() or c.status<>'informe_visita_revision' then raise exception 'Solo el psicólogo asignado puede revisar este informe.' using errcode='42501'; end if;
  update public.child_case_reports set status=case when approve then 'aprobado' else 'rechazado' end,decision_reason=nullif(trim(decision_note),''),updated_at=now() where id=r.id;
  update public.child_interest_cases set status=case when approve then 'visita_hogar_disponible' else 'informe_visita_corregir' end,updated_at=now() where id=c.id;
  insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
  values(c.institution_id,c.family_id,'informe',case when approve then 'Informe de visita aprobado' else 'Informe requiere corrección' end,
    coalesce(nullif(trim(decision_note),''),case when approve then 'El psicólogo aprobó el informe; el caso puede avanzar.' else 'El psicólogo solicitó completar el informe.' end));
end; $$;

create or replace function public.institution_decide_home_evaluation(target_case_id uuid, favorable boolean, decision_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; r public.child_case_reports%rowtype;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;
  select * into r from public.child_case_reports where case_id=c.id and report_type='evaluacion_hogar' order by created_at desc limit 1;
  if not found then raise exception 'No se encontró la evaluación del hogar.'; end if;
  if c.institution_id<>auth.uid() or not public.is_pathhome_institution() or c.status not in ('evaluacion_hogar_revision','evaluacion_hogar_no_favorable') then raise exception 'No puedes decidir esta evaluación.' using errcode='42501'; end if;
  update public.child_case_reports set status=case when favorable then 'favorable' else 'no_favorable' end,decision_reason=nullif(trim(decision_note),''),updated_at=now() where id=r.id;
  insert into public.child_case_decisions(case_id,report_id,institution_id,decision,observations) values(c.id,r.id,c.institution_id,case when favorable then 'favorable' else 'no_favorable' end,nullif(trim(decision_note),''));
  update public.child_interest_cases set institution_decision=case when favorable then 'favorable' else 'no_favorable' end,institution_observations=nullif(trim(decision_note),''),status=case when favorable then 'entrega_disponible' else 'evaluacion_hogar_no_favorable' end,updated_at=now() where id=c.id;
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
  values(c.family_id,c.family_id,'sistema',case when favorable then 'Evaluación del hogar favorable' else 'Evaluación del hogar no favorable' end,
    coalesce(nullif(trim(decision_note),''),'La institución registró su decisión.'));
  if c.psychologist_id is not null then insert into public.family_notifications(family_id,related_family_id,category,title,message) values(c.psychologist_id,c.family_id,'sistema',case when favorable then 'Evaluación del hogar favorable' else 'Evaluación del hogar no favorable' end,coalesce(nullif(trim(decision_note),''),'La institución registró su decisión.')); end if;
end; $$;

create or replace function public.psychologist_close_child_case(target_case_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.child_interest_cases set status='finalizado',closed_at=now(),updated_at=now()
  where id=target_case_id and psychologist_id=auth.uid() and public.is_pathhome_psychologist() and status='entrega_confirmada' and delivery_confirmed_at is not null;
  if not found then raise exception 'El caso solo se cierra después de confirmar la entrega.' using errcode='42501'; end if;
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
  select family_id,family_id,'sistema','Proceso finalizado','La entrega fue confirmada y el caso se cerró.' from public.child_interest_cases where id=target_case_id;
  insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
  select institution_id,family_id,'sistema','Proceso finalizado','El psicólogo confirmó la entrega y cerró el caso.' from public.child_interest_cases where id=target_case_id;
end; $$;

revoke all on function public.family_express_child_interest(uuid),public.child_case_list(text),public.psychologist_claim_child_case(uuid),public.child_case_schedule_appointment(uuid,text,date,time,text),public.child_case_confirm_appointment(uuid),public.child_case_submit_report(uuid,text,text,text,text),public.psychologist_decide_institution_visit_report(uuid,boolean,text),public.institution_decide_home_evaluation(uuid,boolean,text),public.psychologist_close_child_case(uuid) from public,anon;
grant execute on function public.family_express_child_interest(uuid),public.child_case_list(text),public.psychologist_claim_child_case(uuid),public.child_case_schedule_appointment(uuid,text,date,time,text),public.child_case_confirm_appointment(uuid),public.child_case_submit_report(uuid,text,text,text,text),public.psychologist_decide_institution_visit_report(uuid,boolean,text),public.institution_decide_home_evaluation(uuid,boolean,text),public.psychologist_close_child_case(uuid) to authenticated;

do $$ begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then
   if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='child_interest_cases') then alter publication supabase_realtime add table public.child_interest_cases; end if;
   if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='child_case_reports') then alter publication supabase_realtime add table public.child_case_reports; end if;
 end if;
end $$;


-- ============================================================================
-- Archivo fuente: family_applications.sql
-- ============================================================================

-- Respuestas de la solicitud de adopción enviadas por cada familia.
-- Ejecutar después de family_cases.sql e institution_family_review.sql.
create table if not exists public.family_applications (
  family_id uuid primary key references public.profiles(id) on delete cascade,
  answers jsonb not null default '{}'::jsonb,
  submitted_at timestamptz not null default now()
);
alter table public.family_applications enable row level security;
revoke all on public.family_applications from anon, authenticated;
grant select, insert, update on public.family_applications to authenticated;
drop policy if exists "Families manage own application" on public.family_applications;
create policy "Families manage own application" on public.family_applications for all to authenticated
  using (family_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id=auth.uid() and p.account_type='familia'))
  with check (family_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id=auth.uid() and p.account_type='familia'));
drop policy if exists "Institutions read applications" on public.family_applications;
create policy "Institutions read applications" on public.family_applications for select to authenticated
  using ((select public.is_pathhome_institution()));
drop policy if exists "Psychologists read approved applications" on public.family_applications;
create policy "Psychologists read approved applications" on public.family_applications for select to authenticated
  using (exists (select 1 from public.profiles p where p.id=auth.uid() and p.account_type='profesional') and exists (select 1 from public.family_cases c where c.family_id=family_applications.family_id and c.status='aprobada'));
drop function if exists public.admin_list_family_cases();
create function public.admin_list_family_cases()
returns table(family_id uuid, full_name text, email text, status text, approved_at timestamptz, documents jsonb, application jsonb)
language sql stable security definer set search_path = '' as $$
 select p.id, p.full_name, u.email::text, coalesce(c.status,'pendiente'), c.reviewed_at,
 coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id=p.id),'[]'::jsonb),
 (select jsonb_build_object('family_id',a.family_id,'answers',a.answers,'submitted_at',a.submitted_at) from public.family_applications a where a.family_id=p.id)
 from public.profiles p join auth.users u on u.id=p.id left join public.family_cases c on c.family_id=p.id
 where p.account_type='familia' and public.is_pathhome_admin()
 and (exists (select 1 from public.family_documents d where d.family_id=p.id) or exists (select 1 from public.family_applications a where a.family_id=p.id))
 order by p.created_at desc;
$$;
drop function if exists public.institution_list_family_cases();
create function public.institution_list_family_cases()
returns table(family_id uuid, full_name text, email text, status text, approved_at timestamptz, documents jsonb, application jsonb)
language sql stable security definer set search_path = '' as $$
 select p.id, p.full_name, u.email::text, coalesce(c.status,'pendiente'), c.reviewed_at,
 coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id=p.id),'[]'::jsonb),
 (select jsonb_build_object('family_id',a.family_id,'answers',a.answers,'submitted_at',a.submitted_at) from public.family_applications a where a.family_id=p.id)
 from public.profiles p join auth.users u on u.id=p.id left join public.family_cases c on c.family_id=p.id
 where p.account_type='familia' and public.is_pathhome_institution()
 and (exists(select 1 from public.family_documents d where d.family_id=p.id) or exists(select 1 from public.family_applications a where a.family_id=p.id))
 order by p.created_at desc;
$$;
drop function if exists public.psychologist_list_approved_families();
create function public.psychologist_list_approved_families()
returns table(family_id uuid, full_name text, email text, status text, approved_at timestamptz, documents jsonb,
 psychologist_id uuid, assigned_to_me boolean, available_for_claim boolean, application jsonb)
language sql stable security definer set search_path = '' as $$
 select visible.family_id,visible.full_name,visible.email,visible.status,visible.approved_at,visible.documents,
 visible.psychologist_id,visible.assigned_to_me,visible.available_for_claim,
 (select jsonb_build_object('family_id',a.family_id,'answers',a.answers,'submitted_at',a.submitted_at) from public.family_applications a where a.family_id=visible.family_id)
 from (
   select p.id as family_id,p.full_name,u.email::text,c.status,c.reviewed_at as approved_at,
     case when c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null then coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id=p.id),'[]'::jsonb) else '[]'::jsonb end as documents,
     c.psychologist_id,coalesce(c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null,false) as assigned_to_me,
     coalesce(c.psychologist_id is null and c.psychologist_case_closed_at is null,false) as available_for_claim
   from public.family_cases c join public.profiles p on p.id=c.family_id join auth.users u on u.id=p.id
   where c.status='aprobada' and c.psychologist_case_closed_at is null and (c.psychologist_id is null or c.psychologist_id=auth.uid())
    and not exists(select 1 from public.child_interest_cases done where done.family_id=c.family_id and done.status='finalizado')
    and public.is_pathhome_psychologist()
 ) visible;
$$;
revoke all on function public.admin_list_family_cases(), public.institution_list_family_cases(), public.psychologist_list_approved_families() from public,anon;
grant execute on function public.admin_list_family_cases(), public.institution_list_family_cases(), public.psychologist_list_approved_families() to authenticated;


-- ============================================================================
-- Archivo fuente: child_initial_visit_crud.sql
-- ============================================================================

-- CRUD seguro para que la institución responsable edite o cancele la visita inicial.
-- Ejecutar después de child_interest_workflow.sql.

create or replace function public.institution_update_initial_visit(target_case_id uuid, target_date date, target_time time, target_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; a public.family_appointments%rowtype;
begin
  if not public.is_pathhome_institution() then raise exception 'Solo una institución validada puede editar esta cita.' using errcode='42501'; end if;
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found or c.institution_id<>auth.uid() or c.status<>'cita_inicial_programada' then raise exception 'La cita ya no se puede editar.' using errcode='42501'; end if;
  if target_date + target_time <= (now() at time zone 'America/Santo_Domingo') then raise exception 'La hora seleccionada ya pasó. Elige una hora futura.' using errcode='22007'; end if;
  select * into a from public.family_appointments where child_interest_case_id=c.id and appointment_type='visita_inicial' for update;
  if not found or a.attended_at is not null then raise exception 'La cita ya fue atendida o no está disponible.' using errcode='42501'; end if;
  perform set_config('pathhome.child_case_write','on',true);
  update public.family_appointments set appointment_date=target_date,appointment_time=target_time,note=nullif(trim(target_note),'') where id=a.id;
end; $$;

create or replace function public.institution_delete_initial_visit(target_case_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; a public.family_appointments%rowtype;
begin
  if not public.is_pathhome_institution() then raise exception 'Solo una institución validada puede cancelar esta cita.' using errcode='42501'; end if;
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found or c.institution_id<>auth.uid() or c.status<>'cita_inicial_programada' then raise exception 'La cita ya no se puede cancelar.' using errcode='42501'; end if;
  select * into a from public.family_appointments where child_interest_case_id=c.id and appointment_type='visita_inicial' for update;
  if not found or a.attended_at is not null then raise exception 'La cita ya fue atendida o no está disponible.' using errcode='42501'; end if;
  if exists(select 1 from public.child_case_reports where appointment_id=a.id) then raise exception 'La cita ya tiene un informe asociado y no se puede cancelar.' using errcode='42501'; end if;
  perform set_config('pathhome.child_case_write','on',true);
  delete from public.family_appointments where id=a.id;
  update public.child_interest_cases set status='interes_recibido',updated_at=now() where id=c.id;
end; $$;

revoke all on function public.institution_update_initial_visit(uuid,date,time,text),public.institution_delete_initial_visit(uuid) from public,anon;
grant execute on function public.institution_update_initial_visit(uuid,date,time,text),public.institution_delete_initial_visit(uuid) to authenticated;


-- ============================================================================
-- Archivo fuente: appointment_locations.sql
-- ============================================================================

-- Ubicación para las citas familiares. Ejecutar después de
-- child_interest_workflow.sql y child_initial_visit_crud.sql.

alter table public.family_appointments
  add column if not exists appointment_location text;

-- La ubicación forma parte de la información de cita que ven sus participantes.
drop function if exists public.child_case_list(text);
create function public.child_case_list(target_role text default 'auto')
returns table(id uuid,child_id uuid,child_name text,child_age integer,family_id uuid,family_name text,institution_id uuid,
  psychologist_id uuid,status text,institution_decision text,institution_observations text,created_at timestamptz,
  appointment_id uuid,appointment_type text,appointment_date date,appointment_time time,appointment_location text,appointment_note text,attended_at timestamptz,
  report_id uuid,report_type text,report_status text,report_observations text,report_strengths text,report_concerns text,report_recommendation text,report_reason text)
language plpgsql stable security definer set search_path = '' as $$
declare actor_type text;
begin
  select p.account_type into actor_type from public.profiles p where p.id=auth.uid();
  return query select c.id,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else ch.id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then '[Caso asignado]' else ch.name end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else ch.age end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.family_id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then 'Psicólogo asignado' else f.full_name end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.institution_id end,
    c.psychologist_id,c.status,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.institution_decision end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else c.institution_observations end,c.created_at,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_type end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_date end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_time end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.appointment_location end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.note end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else a.attended_at end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.id end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.report_type end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.status end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.observations end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.strengths end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.concerns end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.recommendation end,
    case when actor_type='profesional' and c.psychologist_id is not null and c.psychologist_id<>auth.uid() then null else r.decision_reason end
  from public.child_interest_cases c join public.institution_children ch on ch.id=c.child_id join public.profiles f on f.id=c.family_id
  left join lateral (select x.* from public.family_appointments x where x.child_interest_case_id=c.id order by x.created_at desc limit 1) a on true
  left join lateral (select x.* from public.child_case_reports x where x.case_id=c.id order by x.created_at desc limit 1) r on true
  where (actor_type='institucion' and c.institution_id=auth.uid() and public.is_pathhome_institution())
    or (actor_type='familia' and c.family_id=auth.uid())
    or (actor_type='profesional' and public.is_pathhome_psychologist());
end; $$;
revoke all on function public.child_case_list(text) from public,anon;
grant execute on function public.child_case_list(text) to authenticated;

drop function if exists public.psychologist_list_family_appointments();
create function public.psychologist_list_family_appointments()
returns table(id uuid,family_id uuid,psychologist_id uuid,title text,appointment_date date,appointment_time time,
  appointment_location text,note text,created_at timestamptz,family_name text,attended_at timestamptz,
  child_interest_case_id uuid,appointment_type text)
language sql stable security definer set search_path = '' as $$
  select a.id,a.family_id,a.psychologist_id,a.title,a.appointment_date,a.appointment_time,a.appointment_location,
    a.note,a.created_at,p.full_name,a.attended_at,a.child_interest_case_id,a.appointment_type
  from public.family_appointments a join public.profiles p on p.id=a.family_id
  where a.psychologist_id=auth.uid() and public.is_pathhome_psychologist()
  order by a.appointment_date,a.appointment_time;
$$;
revoke all on function public.psychologist_list_family_appointments() from public,anon;
grant execute on function public.psychologist_list_family_appointments() to authenticated;

drop function if exists public.child_case_schedule_appointment(uuid,text,date,time,text);
drop function if exists public.child_case_schedule_appointment(uuid,text,date,time,text,text);
create function public.child_case_schedule_appointment(target_case_id uuid, appointment_kind text, target_date date, target_time time, appointment_note text, target_location text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; result_id uuid; expected_status text; family_home_address text;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;
  if not ((appointment_kind='visita_inicial' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status in ('interes_recibido','cita_inicial_programada'))
    or (appointment_kind='visita_hogar' and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() and c.status='visita_hogar_disponible')
    or (appointment_kind='entrega' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status='entrega_disponible')) then raise exception 'No tienes permiso para agendar esta cita en la etapa actual.' using errcode='42501'; end if;
  if target_date + target_time <= (now() at time zone 'America/Santo_Domingo') then raise exception 'La hora seleccionada ya pasó. Elige una hora futura.' using errcode='22007'; end if;
  if appointment_kind='visita_hogar' then
    select nullif(trim(p.home_address), '') into family_home_address from public.profiles p where p.id=c.family_id;
    if family_home_address is null then raise exception 'La familia debe registrar la dirección de su hogar antes de agendar la visita.' using errcode='23514'; end if;
    target_location := family_home_address;
  elsif nullif(trim(target_location),'') is null then
    raise exception 'Escribe la dirección de la cita.';
  end if;
  insert into public.family_appointments(family_id,psychologist_id,institution_id,organizer_id,child_interest_case_id,appointment_type,title,appointment_date,appointment_time,appointment_location,note)
  values(c.family_id,c.psychologist_id,c.institution_id,auth.uid(),c.id,appointment_kind,
    case appointment_kind when 'visita_inicial' then 'Visita inicial en la institución' when 'visita_hogar' then 'Visita al hogar' else 'Coordinación de entrega' end,
    target_date,target_time,trim(target_location),appointment_note)
  returning id into result_id;
  expected_status := case appointment_kind when 'visita_inicial' then 'cita_inicial_programada' when 'visita_hogar' then 'cita_hogar_programada' else 'cita_entrega_programada' end;
  update public.child_interest_cases set status=expected_status,updated_at=now() where id=c.id;
  if appointment_kind='visita_hogar' then
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message) values(c.institution_id,c.family_id,'informe','Visita al hogar agendada','El psicólogo responsable programó la visita al hogar.');
  end if;
  return result_id;
end; $$;
revoke all on function public.child_case_schedule_appointment(uuid,text,date,time,text,text) from public,anon;
grant execute on function public.child_case_schedule_appointment(uuid,text,date,time,text,text) to authenticated;

drop function if exists public.institution_update_initial_visit(uuid,date,time,text);
drop function if exists public.institution_update_initial_visit(uuid,date,time,text,text);
create function public.institution_update_initial_visit(target_case_id uuid, target_date date, target_time time, target_note text, target_location text)
returns void language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; a public.family_appointments%rowtype;
begin
  if not public.is_pathhome_institution() then raise exception 'Solo una institución validada puede editar esta cita.' using errcode='42501'; end if;
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found or c.institution_id<>auth.uid() or c.status<>'cita_inicial_programada' then raise exception 'La cita ya no se puede editar.' using errcode='42501'; end if;
  if target_date + target_time <= (now() at time zone 'America/Santo_Domingo') then raise exception 'La hora seleccionada ya pasó. Elige una hora futura.' using errcode='22007'; end if;
  if nullif(trim(target_location),'') is null then raise exception 'Escribe la dirección de la cita.'; end if;
  select * into a from public.family_appointments where child_interest_case_id=c.id and appointment_type='visita_inicial' for update;
  if not found or a.attended_at is not null then raise exception 'La cita ya fue atendida o no está disponible.' using errcode='42501'; end if;
  perform set_config('pathhome.child_case_write','on',true);
  update public.family_appointments set appointment_date=target_date,appointment_time=target_time,note=nullif(trim(target_note),''),appointment_location=trim(target_location) where id=a.id;
end; $$;
revoke all on function public.institution_update_initial_visit(uuid,date,time,text,text) from public,anon;
grant execute on function public.institution_update_initial_visit(uuid,date,time,text,text) to authenticated;

create or replace function public.notify_family_appointment_change()
returns trigger language plpgsql security definer set search_path = '' as $$
declare family_message text;
begin
  if tg_op = 'DELETE' then
    insert into public.family_notifications(family_id,category,title,message) values(old.family_id,'cita','Cita cancelada','La cita "'||old.title||'" del '||to_char(old.appointment_date,'DD/MM/YYYY')||' fue cancelada.');
    if old.psychologist_id is not null then insert into public.family_notifications(family_id,category,title,message) values(old.psychologist_id,'cita','Cita cancelada','Una cita de tu agenda fue cancelada.'); end if;
    return old;
  end if;
  if tg_op='UPDATE' and old.title is not distinct from new.title and old.appointment_date is not distinct from new.appointment_date
    and old.appointment_time is not distinct from new.appointment_time and old.note is not distinct from new.note
    and old.appointment_location is not distinct from new.appointment_location then return new; end if;
  family_message := '"'||new.title||'" está programada para el '||to_char(new.appointment_date,'DD/MM/YYYY')||' a las '||left(new.appointment_time::text,5)||'.'
    || case when nullif(trim(new.appointment_location),'') is null then '' else ' Ubicación: '||trim(new.appointment_location)||'.' end;
  insert into public.family_notifications(family_id,category,title,message) values(new.family_id,'cita',case when tg_op='INSERT' then 'Nueva cita agendada' else 'Cita actualizada' end,family_message);
  if new.psychologist_id is not null then insert into public.family_notifications(family_id,category,title,message) values(new.psychologist_id,'cita',case when tg_op='INSERT' then 'Cita agendada' else 'Cita actualizada' end,'Tu agenda fue actualizada.'); end if;
  return new;
end; $$;


-- ============================================================================
-- Archivo fuente: appointment_same_day_fix.sql
-- ============================================================================

-- Permite agendar para hoy únicamente si la hora sigue siendo futura
-- en la zona horaria de República Dominicana.
create or replace function public.child_case_schedule_appointment(
  target_case_id uuid,
  appointment_kind text,
  target_date date,
  target_time time,
  appointment_note text,
  target_location text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  c public.child_interest_cases%rowtype;
  result_id uuid;
  expected_status text;
  family_home_address text;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;

  if not (
    (appointment_kind='visita_inicial' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status in ('interes_recibido','cita_inicial_programada'))
    or (appointment_kind='visita_hogar' and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() and c.status='visita_hogar_disponible')
    or (appointment_kind='entrega' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status='entrega_disponible')
  ) then
    raise exception 'No tienes permiso para agendar esta cita en la etapa actual.' using errcode='42501';
  end if;

  if target_date + target_time <= (now() at time zone 'America/Santo_Domingo') then
    raise exception 'La hora seleccionada ya pasó. Elige una hora futura.' using errcode='22007';
  end if;

  if appointment_kind='visita_hogar' then
    select nullif(trim(p.home_address), '') into family_home_address
    from public.profiles p where p.id=c.family_id;
    if family_home_address is null then
      raise exception 'La familia debe registrar la dirección de su hogar antes de agendar la visita.' using errcode='23514';
    end if;
    target_location := family_home_address;
  elsif nullif(trim(target_location),'') is null then
    raise exception 'Escribe la dirección de la cita.';
  end if;

  insert into public.family_appointments(
    family_id,psychologist_id,institution_id,organizer_id,child_interest_case_id,
    appointment_type,title,appointment_date,appointment_time,appointment_location,note
  ) values (
    c.family_id,c.psychologist_id,c.institution_id,auth.uid(),c.id,appointment_kind,
    case appointment_kind
      when 'visita_inicial' then 'Visita inicial en la institución'
      when 'visita_hogar' then 'Visita al hogar'
      else 'Coordinación de entrega'
    end,
    target_date,target_time,trim(target_location),appointment_note
  ) returning id into result_id;

  expected_status := case appointment_kind
    when 'visita_inicial' then 'cita_inicial_programada'
    when 'visita_hogar' then 'cita_hogar_programada'
    else 'cita_entrega_programada'
  end;
  update public.child_interest_cases set status=expected_status,updated_at=now() where id=c.id;

  if appointment_kind='visita_hogar' then
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
    values(c.institution_id,c.family_id,'informe','Visita al hogar agendada','El psicólogo responsable programó la visita al hogar.');
  end if;
  return result_id;
end;
$$;

revoke all on function public.child_case_schedule_appointment(uuid,text,date,time,text,text) from public,anon;
grant execute on function public.child_case_schedule_appointment(uuid,text,date,time,text,text) to authenticated;


-- ============================================================================
-- Archivo fuente: family_catalog_approval_gate.sql
-- ============================================================================

-- El catálogo solo se habilita si la documentación fue aprobada y la institución
-- aceptó el informe psicológico más reciente. La aprobación documental por sí sola
-- nunca da acceso. Ejecutar después de family_psychological_reports.sql.

create or replace function public.family_can_access_child_catalog()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare latest_status text; latest_updated timestamptz; reset_at timestamptz;
begin
  if not exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_type='familia') then return false; end if;
  if not exists(select 1 from public.family_cases c where c.family_id=auth.uid() and c.status='aprobada') then return false; end if;
  if pg_catalog.to_regclass('public.family_psych_reports') is null then return false; end if;
  execute 'select r.status,r.updated_at from public.family_psych_reports r where r.family_id=$1 order by r.updated_at desc limit 1'
    into latest_status,latest_updated using auth.uid();
  if latest_updated is null then return false; end if;
  if pg_catalog.to_regclass('public.family_psych_report_resets') is not null then
    execute 'select x.updated_at from public.family_psych_report_resets x where x.family_id=$1'
      into reset_at using auth.uid();
  end if;
  if reset_at is not null and reset_at>=latest_updated then return false; end if;
  return latest_status='aceptada';
end; $$;
revoke all on function public.family_can_access_child_catalog() from public,anon;
grant execute on function public.family_can_access_child_catalog() to authenticated;


-- ============================================================================
-- Archivo fuente: child_catalog_reservation.sql
-- ============================================================================

-- Reserva de perfiles desde que una familia expresa interés.
-- Ejecutar después de institution_children.sql y child_interest_workflow.sql.
-- El historial se conserva; la RPC del catálogo simplemente deja de devolver el perfil.

-- Una familia que ya eligió a un niño no vuelve a entrar al catálogo, incluso
-- si intenta abrir la ruta directamente o repetir la solicitud desde el cliente.
create or replace function public.family_can_access_child_catalog()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare latest_status text; latest_updated timestamptz; reset_at timestamptz;
begin
  if not exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_type='familia') then return false; end if;
  if exists(select 1 from public.child_interest_cases c where c.family_id=auth.uid()) then return false; end if;
  if not exists(select 1 from public.family_cases c where c.family_id=auth.uid() and c.status='aprobada') then return false; end if;
  if pg_catalog.to_regclass('public.family_psych_reports') is null then return false; end if;
  execute 'select r.status,r.updated_at from public.family_psych_reports r where r.family_id=$1 order by r.updated_at desc limit 1'
    into latest_status,latest_updated using auth.uid();
  if latest_updated is null then return false; end if;
  if pg_catalog.to_regclass('public.family_psych_report_resets') is not null then
    execute 'select x.updated_at from public.family_psych_report_resets x where x.family_id=$1' into reset_at using auth.uid();
  end if;
  if reset_at is not null and reset_at>=latest_updated then return false; end if;
  return latest_status='aceptada';
end; $$;
revoke all on function public.family_can_access_child_catalog() from public,anon;
grant execute on function public.family_can_access_child_catalog() to authenticated;

create or replace function public.family_list_catalog_children()
returns table(id uuid, name text, age integer, gender text, institution_name text, summary text,
  characteristics text[], interests text[], photo_path text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.family_can_access_child_catalog() then
    raise exception 'El catálogo solo está disponible para familias aprobadas.' using errcode = '42501';
  end if;
  return query
    select c.id, c.name, c.age, c.gender, c.institution_name, c.summary, c.characteristics, c.interests, c.photo_path
    from public.institution_children c
    where not exists(select 1 from public.child_interest_cases x where x.child_id=c.id)
    order by c.created_at desc;
end;
$$;
revoke all on function public.family_list_catalog_children() from public, anon;
grant execute on function public.family_list_catalog_children() to authenticated;

create or replace function public.family_express_child_interest(target_child_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare child_row public.institution_children%rowtype; new_case uuid;
begin
  if not public.family_can_access_child_catalog() then
    raise exception 'Tu familia aún no tiene acceso al catálogo.' using errcode='42501';
  end if;
  -- Serializa las selecciones del mismo perfil para impedir que dos familias lo reserven.
  select * into child_row from public.institution_children where id=target_child_id for update;
  if not found then raise exception 'El perfil ya no está disponible.' using errcode='P0002'; end if;
  if exists(select 1 from public.child_interest_cases where child_id=child_row.id) then
    raise exception 'Este niño ya fue seleccionado por otra familia y no está disponible.' using errcode='23505';
  end if;
  insert into public.child_interest_cases(child_id,institution_id,family_id)
  values(child_row.id,child_row.institution_id,auth.uid()) returning id into new_case;
  insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
  select child_row.institution_id,auth.uid(),'informe','Nuevo interés familiar',
    (select full_name from public.profiles where id=auth.uid()) || ' expresó interés en ' || child_row.name || '.';
  return new_case;
end; $$;
revoke all on function public.family_express_child_interest(uuid) from public, anon;
grant execute on function public.family_express_child_interest(uuid) to authenticated;


-- ============================================================================
-- Archivo fuente: child_home_evaluation_appointment_fix.sql
-- ============================================================================

-- Corrige la relación entre el informe de evaluación del hogar y su cita.
-- El informe es de tipo evaluacion_hogar, pero su cita asociada es visita_hogar.

create or replace function public.child_case_submit_report(target_case_id uuid, observations text, strengths text, concerns text, recommendation text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; a public.family_appointments%rowtype; kind text; report_uuid uuid;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;
  if c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status in ('informe_visita_pendiente','informe_visita_corregir') then kind:='visita_inicial';
  elsif c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() and c.status='evaluacion_hogar_pendiente' then kind:='evaluacion_hogar';
  else raise exception 'No puedes enviar un informe en la etapa actual.' using errcode='42501'; end if;
  if nullif(trim(coalesce(observations,'')),'') is null or nullif(trim(coalesce(recommendation,'')),'') is null then raise exception 'Completa las observaciones y la recomendación.'; end if;
  select * into a from public.family_appointments
    where child_interest_case_id=c.id
      and appointment_type=case kind when 'visita_inicial' then 'visita_inicial' when 'evaluacion_hogar' then 'visita_hogar' end
    order by created_at desc limit 1;
  if not found then raise exception 'No se encontró la cita de esta etapa.'; end if;
  insert into public.child_case_reports(case_id,appointment_id,author_id,report_type,observations,strengths,concerns,recommendation)
  values(c.id,a.id,auth.uid(),kind,trim(observations),trim(coalesce(strengths,'')),trim(coalesce(concerns,'')),trim(recommendation)) returning id into report_uuid;
  update public.child_interest_cases set status=case kind when 'visita_inicial' then 'informe_visita_revision' else 'evaluacion_hogar_revision' end,updated_at=now() where id=c.id;
  if kind='visita_inicial' then
    if c.psychologist_id is not null then insert into public.family_notifications(family_id,related_family_id,category,title,message) values(c.psychologist_id,c.family_id,'sistema','Informe institucional disponible','La institución envió el informe de la visita inicial para tu revisión.'); end if;
  else
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message) values(c.institution_id,c.family_id,'informe','Evaluación del hogar recibida','El psicólogo responsable envió la evaluación del hogar.');
  end if;
  return report_uuid;
end; $$;

revoke all on function public.child_case_submit_report(uuid,text,text,text,text) from public,anon;
grant execute on function public.child_case_submit_report(uuid,text,text,text,text) to authenticated;


-- ============================================================================
-- Archivo fuente: psychologist_early_family_assignment.sql
-- ============================================================================

-- Asignación del expediente familiar aprobado al psicólogo antes de la
-- evaluación y del catálogo. Ejecutar después de family_cases.sql,
-- institution_family_review.sql, family_notifications.sql,
-- family_psychological_reports.sql, child_interest_workflow.sql y
-- child_catalog_reservation.sql.

alter table public.family_cases
  add column if not exists psychologist_id uuid references public.profiles(id) on delete set null,
  add column if not exists psychologist_assigned_at timestamptz,
  add column if not exists psychologist_case_closed_at timestamptz;

create or replace function public.protect_family_case_psychologist_assignment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if current_setting('pathhome.psychologist_assignment',true) is distinct from 'on'
    and ((tg_op='INSERT' and new.psychologist_id is not null)
      or (tg_op='UPDATE' and (old.psychologist_id is distinct from new.psychologist_id
        or old.psychologist_assigned_at is distinct from new.psychologist_assigned_at
        or old.psychologist_case_closed_at is distinct from new.psychologist_case_closed_at))) then
    raise exception 'La asignación del psicólogo solo puede cambiarse desde el flujo de casos.' using errcode='42501';
  end if;
  return new;
end;
$$;
drop trigger if exists protect_family_case_psychologist_assignment on public.family_cases;
create trigger protect_family_case_psychologist_assignment before insert or update on public.family_cases
  for each row execute function public.protect_family_case_psychologist_assignment();
revoke all on function public.protect_family_case_psychologist_assignment() from public,anon,authenticated;
do $$ begin
  perform set_config('pathhome.psychologist_assignment','on',true);
  update public.family_cases f set psychologist_id=null,psychologist_case_closed_at=coalesce(f.psychologist_case_closed_at,now())
  where exists(select 1 from public.child_interest_cases c where c.family_id=f.family_id and c.status='finalizado');
  update public.family_cases f set psychologist_id=c.psychologist_id,psychologist_assigned_at=coalesce(f.psychologist_assigned_at,c.updated_at,now())
  from public.child_interest_cases c
  where c.family_id=f.family_id and f.status='aprobada' and f.psychologist_id is null
    and f.psychologist_case_closed_at is null and c.psychologist_id is not null and c.status<>'finalizado'
    and not exists(select 1 from public.child_interest_cases finished where finished.family_id=f.family_id and finished.status='finalizado');
end $$;

drop policy if exists "Psychologists read approved families" on public.family_cases;
create policy "Psychologists read approved families" on public.family_cases for select to authenticated
  using (status='aprobada' and psychologist_case_closed_at is null and (psychologist_id is null or psychologist_id=auth.uid())
    and not exists(select 1 from public.child_interest_cases done where done.family_id=family_cases.family_id and done.status='finalizado')
    and public.is_pathhome_psychologist());
drop policy if exists "Psychologists read family documents" on public.family_documents;
create policy "Psychologists read family documents" on public.family_documents for select to authenticated
  using (exists(select 1 from public.family_cases c where c.family_id=family_documents.family_id and c.status='aprobada'
    and c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null) and public.is_pathhome_psychologist());
drop policy if exists "Psychologists read approved family files" on storage.objects;
create policy "Psychologists read approved family files" on storage.objects for select to authenticated
  using (bucket_id='family-documents' and exists(select 1 from public.family_cases c
    where c.family_id::text=(storage.foldername(name))[1] and c.status='aprobada'
      and c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null) and public.is_pathhome_psychologist());

drop function if exists public.psychologist_list_approved_families();
create function public.psychologist_list_approved_families()
returns table(family_id uuid,full_name text,email text,status text,approved_at timestamptz,documents jsonb,
  psychologist_id uuid,assigned_to_me boolean,available_for_claim boolean)
language sql stable security definer set search_path = '' as $$
  select visible.family_id,visible.full_name,visible.email,visible.status,visible.approved_at,visible.documents,
    visible.psychologist_id,visible.assigned_to_me,visible.available_for_claim
  from (
    select p.id as family_id,p.full_name,u.email::text,c.status,c.reviewed_at as approved_at,
      case when c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null
        then coalesce((select jsonb_agg(to_jsonb(d) order by d.created_at desc) from public.family_documents d where d.family_id=p.id),'[]'::jsonb)
        else '[]'::jsonb end as documents,
      c.psychologist_id,coalesce(c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null,false) as assigned_to_me,
      coalesce(c.psychologist_id is null and c.psychologist_case_closed_at is null,false) as available_for_claim
    from public.family_cases c join public.profiles p on p.id=c.family_id join auth.users u on u.id=p.id
    where c.status='aprobada' and c.psychologist_case_closed_at is null
      and (c.psychologist_id is null or c.psychologist_id=auth.uid())
      and not exists(select 1 from public.child_interest_cases done where done.family_id=c.family_id and done.status='finalizado')
      and public.is_pathhome_psychologist()
    union all
    select p.id,p.full_name,u.email::text,'finalizado'::text,f.reviewed_at,'[]'::jsonb,auth.uid(),false,false
    from public.child_interest_cases done join public.profiles p on p.id=done.family_id join auth.users u on u.id=p.id
    left join public.family_cases f on f.family_id=done.family_id
    where done.psychologist_id=auth.uid() and done.status='finalizado' and public.is_pathhome_psychologist()
  ) visible
  order by (visible.status='finalizado'),visible.assigned_to_me desc,visible.approved_at desc nulls last;
$$;
revoke all on function public.psychologist_list_approved_families() from public,anon;
grant execute on function public.psychologist_list_approved_families() to authenticated;

create or replace function public.psychologist_claim_family_case(target_family_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare active_case_name text;
begin
  if not public.is_pathhome_psychologist() then raise exception 'Solo un psicólogo verificado puede tomar expedientes.' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(auth.uid()::text,531));
  select 'la vinculación de '||ch.name||' para la familia '||p.full_name into active_case_name
  from public.child_interest_cases c join public.institution_children ch on ch.id=c.child_id
  join public.profiles p on p.id=c.family_id
  where c.psychologist_id=auth.uid() and c.status<>'finalizado' order by c.updated_at desc limit 1;
  if active_case_name is null then
    select 'el expediente de la familia '||p.full_name into active_case_name
    from public.family_cases c join public.profiles p on p.id=c.family_id
    where c.psychologist_id=auth.uid() and c.status='aprobada' and c.psychologist_case_closed_at is null
      and not exists(select 1 from public.child_interest_cases done where done.family_id=c.family_id and done.status='finalizado')
      and (exists(select 1 from public.family_psych_reports r where r.family_id=c.family_id and r.psychologist_id=auth.uid() and r.status in ('pendiente','rechazada'))
        or exists(select 1 from public.family_appointments a where a.family_id=c.family_id and a.psychologist_id=auth.uid() and a.child_interest_case_id is null
          and ((a.appointment_date>=current_date and a.attended_at is null)
            or (a.attended_at is not null and not exists(select 1 from public.family_psych_reports r where r.appointment_id=a.id))))) limit 1;
  end if;
  if active_case_name is null then
    select 'la cita de evaluación de la familia '||coalesce(p.full_name,'') into active_case_name
    from public.family_appointments a join public.profiles p on p.id=a.family_id
    where a.psychologist_id=auth.uid() and a.child_interest_case_id is null and a.family_id<>target_family_id
      and ((a.appointment_date>=current_date and a.attended_at is null)
        or (a.attended_at is not null and not exists(select 1 from public.family_psych_reports r where r.appointment_id=a.id)))
      and not exists(select 1 from public.child_interest_cases done where done.family_id=a.family_id and done.status='finalizado') limit 1;
  end if;
  if active_case_name is null then
    select 'la evaluación de la familia '||coalesce(p.full_name,'') into active_case_name
    from public.family_psych_reports r join public.profiles p on p.id=r.family_id
    where r.psychologist_id=auth.uid() and r.status in ('pendiente','rechazada') and r.family_id<>target_family_id
      and not exists(select 1 from public.child_interest_cases done where done.family_id=r.family_id and done.status='finalizado') limit 1;
  end if;
  if active_case_name is not null then raise exception 'Ya tienes activo %. Finalízalo antes de tomar otro expediente.',active_case_name using errcode='23514'; end if;
  perform set_config('pathhome.psychologist_assignment','on',true);
  with released as (
    update public.family_cases f set psychologist_id=null,psychologist_assigned_at=null
    where f.psychologist_id=auth.uid() and f.status='aprobada' and f.psychologist_case_closed_at is null and f.family_id<>target_family_id
      and not exists(select 1 from public.child_interest_cases c where c.family_id=f.family_id and c.status<>'finalizado')
      and not exists(select 1 from public.family_psych_reports r where r.family_id=f.family_id and r.psychologist_id=auth.uid() and r.status in ('pendiente','rechazada'))
      and not exists(select 1 from public.family_appointments a where a.family_id=f.family_id and a.psychologist_id=auth.uid() and a.child_interest_case_id is null
        and ((a.appointment_date>=current_date and a.attended_at is null)
          or (a.attended_at is not null and not exists(select 1 from public.family_psych_reports r where r.appointment_id=a.id))))
    returning f.family_id
  )
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
  select released.family_id,released.family_id,'sistema','Expediente disponible para reasignación',
    'El expediente sigue aprobado, pero el psicólogo asignado no había iniciado citas ni informes. La institución podrá asignarlo a otro psicólogo.'
  from released;
  update public.family_cases set psychologist_id=auth.uid(),psychologist_assigned_at=coalesce(psychologist_assigned_at,now())
    where family_id=target_family_id and status='aprobada' and psychologist_case_closed_at is null
      and (psychologist_id is null or psychologist_id=auth.uid());
  if not found then raise exception 'Este expediente ya fue tomado o no está disponible.' using errcode='23505'; end if;
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
    values(target_family_id,target_family_id,'sistema','Psicólogo asignado','Un psicólogo tomó tu expediente y dará seguimiento a tu evaluación. Revisa tus citas y notificaciones para conocer los próximos pasos.');
end;
$$;
revoke all on function public.psychologist_claim_family_case(uuid) from public,anon;
grant execute on function public.psychologist_claim_family_case(uuid) to authenticated;

create or replace function public.notify_approved_family_to_psychologists()
returns trigger language plpgsql security definer set search_path = '' as $$
declare family_name text;
begin
  if new.status<>'aprobada' or (tg_op='UPDATE' and old.status is not distinct from new.status) then return new; end if;
  select p.full_name into family_name from public.profiles p where p.id=new.family_id;
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
  select p.id,new.family_id,'sistema','Nuevo expediente disponible',coalesce(family_name,'Una familia')||' tiene un expediente aprobado disponible para tomar.'
  from public.profiles p join public.verification_requests v on v.user_id=p.id
  where p.account_type='profesional' and v.account_type='profesional' and v.status='aprobada';
  return new;
end;
$$;
revoke all on function public.notify_approved_family_to_psychologists() from public,anon,authenticated;
drop trigger if exists approved_family_available_to_psychologists on public.family_cases;
create trigger approved_family_available_to_psychologists after insert or update of status on public.family_cases
  for each row execute function public.notify_approved_family_to_psychologists();

create or replace function public.family_express_child_interest(target_child_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare child_row public.institution_children%rowtype; new_case uuid; assigned_psychologist uuid;
begin
  if not public.family_can_access_child_catalog() then raise exception 'Tu familia aún no tiene acceso al catálogo.' using errcode='42501'; end if;
  select c.psychologist_id into assigned_psychologist from public.family_cases c
    where c.family_id=auth.uid() and c.status='aprobada' and c.psychologist_case_closed_at is null;
  select * into child_row from public.institution_children where id=target_child_id for update;
  if not found then raise exception 'El perfil ya no está disponible.' using errcode='P0002'; end if;
  if exists(select 1 from public.child_interest_cases where child_id=child_row.id) then raise exception 'Este niño ya fue seleccionado por otra familia y no está disponible.' using errcode='23505'; end if;
  insert into public.child_interest_cases(child_id,institution_id,family_id,psychologist_id)
    values(child_row.id,child_row.institution_id,auth.uid(),assigned_psychologist) returning id into new_case;
  insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
    values(child_row.institution_id,auth.uid(),'informe','Nuevo interés familiar',(select full_name from public.profiles where id=auth.uid())||' expresó interés en '||child_row.name||'.');
  return new_case;
end;
$$;

create or replace function public.psychologist_claim_child_case(target_case_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; pending_report boolean; active_case_name text;
begin
  if not public.is_pathhome_psychologist() then raise exception 'Solo un psicólogo validado puede tomar casos.' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(auth.uid()::text,531));
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found or c.status='finalizado' or c.psychologist_id is not null then raise exception 'El caso ya fue asignado o no está disponible.'; end if;
  select 'la vinculación de '||ch.name||' para la familia '||p.full_name into active_case_name
  from public.child_interest_cases x join public.institution_children ch on ch.id=x.child_id join public.profiles p on p.id=x.family_id
  where x.psychologist_id=auth.uid() and x.status<>'finalizado' and x.id<>target_case_id order by x.updated_at desc limit 1;
  if active_case_name is null then select 'el expediente de la familia '||p.full_name into active_case_name from public.family_cases x join public.profiles p on p.id=x.family_id
    where x.psychologist_id=auth.uid() and x.status='aprobada' and x.psychologist_case_closed_at is null and x.family_id<>c.family_id
      and not exists(select 1 from public.child_interest_cases done where done.family_id=x.family_id and done.status='finalizado')
      and (exists(select 1 from public.family_psych_reports r where r.family_id=x.family_id and r.psychologist_id=auth.uid() and r.status in ('pendiente','rechazada'))
        or exists(select 1 from public.family_appointments a where a.family_id=x.family_id and a.psychologist_id=auth.uid() and a.child_interest_case_id is null
          and ((a.appointment_date>=current_date and a.attended_at is null)
            or (a.attended_at is not null and not exists(select 1 from public.family_psych_reports r where r.appointment_id=a.id))))) limit 1; end if;
  if active_case_name is null then select 'la cita de evaluación de la familia '||coalesce(p.full_name,'') into active_case_name from public.family_appointments a join public.profiles p on p.id=a.family_id
    where a.psychologist_id=auth.uid() and a.child_interest_case_id is null and a.family_id<>c.family_id
      and ((a.appointment_date>=current_date and a.attended_at is null)
        or (a.attended_at is not null and not exists(select 1 from public.family_psych_reports r where r.appointment_id=a.id)))
      and not exists(select 1 from public.child_interest_cases done where done.family_id=a.family_id and done.status='finalizado') limit 1; end if;
  if active_case_name is null then select 'la evaluación de la familia '||coalesce(p.full_name,'') into active_case_name from public.family_psych_reports r join public.profiles p on p.id=r.family_id
    where r.psychologist_id=auth.uid() and r.status in ('pendiente','rechazada') and r.family_id<>c.family_id
      and not exists(select 1 from public.child_interest_cases done where done.family_id=r.family_id and done.status='finalizado') limit 1; end if;
  if active_case_name is not null then raise exception 'Primero finaliza % antes de tomar otro caso.',active_case_name using errcode='23514'; end if;
  if exists(select 1 from public.family_cases f where f.family_id=c.family_id and f.status='aprobada' and f.psychologist_case_closed_at is null and f.psychologist_id is not null and f.psychologist_id<>auth.uid()
    and not exists(select 1 from public.child_interest_cases done where done.family_id=f.family_id and done.status='finalizado')) then
    raise exception 'El expediente familiar ya está asignado a otro psicólogo.' using errcode='23514';
  end if;
  perform set_config('pathhome.psychologist_assignment','on',true);
  with released as (
    update public.family_cases f set psychologist_id=null,psychologist_assigned_at=null
    where f.psychologist_id=auth.uid() and f.status='aprobada' and f.psychologist_case_closed_at is null and f.family_id<>c.family_id
      and not exists(select 1 from public.child_interest_cases x where x.family_id=f.family_id and x.status<>'finalizado')
      and not exists(select 1 from public.family_psych_reports r where r.family_id=f.family_id and r.psychologist_id=auth.uid() and r.status in ('pendiente','rechazada'))
      and not exists(select 1 from public.family_appointments a where a.family_id=f.family_id and a.psychologist_id=auth.uid() and a.child_interest_case_id is null
        and ((a.appointment_date>=current_date and a.attended_at is null)
          or (a.attended_at is not null and not exists(select 1 from public.family_psych_reports r where r.appointment_id=a.id))))
    returning f.family_id
  )
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
  select released.family_id,released.family_id,'sistema','Expediente disponible para reasignación',
    'El expediente sigue aprobado, pero el psicólogo asignado no había iniciado citas ni informes. La institución podrá asignarlo a otro psicólogo.'
  from released;
  update public.family_cases set psychologist_id=auth.uid(),psychologist_assigned_at=coalesce(psychologist_assigned_at,now())
    where family_id=c.family_id and status='aprobada' and psychologist_case_closed_at is null and psychologist_id is null;
  update public.child_interest_cases set psychologist_id=auth.uid(),updated_at=now() where id=target_case_id and psychologist_id is null;
  if not found then raise exception 'El caso ya fue asignado o no está disponible.'; end if;
  perform set_config('pathhome.child_case_write','on',true);
  update public.family_appointments set psychologist_id=auth.uid() where child_interest_case_id=target_case_id and appointment_type='visita_inicial' and psychologist_id is null;
  select exists(select 1 from public.child_case_reports where case_id=target_case_id and report_type='visita_inicial' and status='pendiente_revision') into pending_report;
  if pending_report then insert into public.family_notifications(family_id,related_family_id,category,title,message)
    values(auth.uid(),c.family_id,'sistema','Informe institucional pendiente de revisión','La institución ya envió el informe de la visita inicial para tu caso.'); end if;
end;
$$;

create or replace function public.psychologist_close_child_case(target_case_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare family_to_release uuid;
begin
  if not public.is_pathhome_psychologist() then raise exception 'Solo un psicólogo validado puede cerrar casos.' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(auth.uid()::text,531));
  update public.child_interest_cases set status='finalizado',closed_at=now(),updated_at=now()
    where id=target_case_id and psychologist_id=auth.uid() and status='entrega_confirmada' and delivery_confirmed_at is not null returning family_id into family_to_release;
  if family_to_release is null then raise exception 'El caso solo se cierra después de confirmar la entrega.' using errcode='42501'; end if;
  perform set_config('pathhome.psychologist_assignment','on',true);
  update public.family_cases set psychologist_id=null,psychologist_case_closed_at=now()
    where family_id=family_to_release and psychologist_id=auth.uid() and status='aprobada';
  insert into public.family_notifications(family_id,related_family_id,category,title,message)
    values(family_to_release,family_to_release,'sistema','Proceso finalizado','La entrega fue confirmada y el caso se cerró.');
  insert into public.institution_notifications(institution_id,related_family_id,category,title,message)
    select institution_id,family_id,'sistema','Proceso finalizado','El psicólogo confirmó la entrega y cerró el caso.' from public.child_interest_cases where id=target_case_id;
end;
$$;

drop policy if exists "Psychologists schedule approved families" on public.family_appointments;
create policy "Psychologists schedule approved families" on public.family_appointments for insert to authenticated
  with check (child_interest_case_id is null and psychologist_id=auth.uid() and public.is_pathhome_psychologist()
    and exists(select 1 from public.family_cases c where c.family_id=family_appointments.family_id and c.status='aprobada' and c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null));
drop policy if exists "Psychologists update their scheduled appointments" on public.family_appointments;
create policy "Psychologists update their scheduled appointments" on public.family_appointments for update to authenticated
  using (psychologist_id=auth.uid() and child_interest_case_id is null)
  with check (psychologist_id=auth.uid() and child_interest_case_id is null and public.is_pathhome_psychologist()
    and exists(select 1 from public.family_cases c where c.family_id=family_appointments.family_id and c.status='aprobada' and c.psychologist_id=auth.uid() and c.psychologist_case_closed_at is null));

do $$ begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
    and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='family_cases') then
    alter publication supabase_realtime add table public.family_cases;
  end if;
end $$;


-- ============================================================================
-- Archivo fuente: family_child_case_notifications.sql
-- ============================================================================

-- Notifica a cada familia los cambios que se muestran en el recuadro del inicio.
-- Ejecutar después de family_notifications.sql y child_interest_workflow.sql.

create or replace function public.notify_family_child_case_stage()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  notification_title text;
  notification_message text;
  correction_reason text;
begin
  if tg_op = 'UPDATE' and old.status is not distinct from new.status then
    return new;
  end if;

  case new.status
    when 'interes_recibido' then
      notification_title := 'Interés recibido';
      notification_message := 'La institución recibió tu interés por el niño o la niña. Espera a que programe la visita inicial.';
    when 'informe_visita_pendiente' then
      notification_title := 'Asistencia confirmada';
      notification_message := 'La institución confirmó tu asistencia a la visita inicial. Espera a que envíe el informe al psicólogo.';
    when 'informe_visita_revision' then
      notification_title := 'Informe enviado al psicólogo';
      notification_message := 'La institución ya envió el informe de la visita inicial al psicólogo. Espera a que lo revise.';
    when 'informe_visita_corregir' then
      select r.decision_reason into correction_reason
      from public.child_case_reports r
      where r.case_id = new.id and r.report_type = 'visita_inicial'
      order by r.updated_at desc limit 1;
      notification_title := 'El informe necesita una corrección';
      notification_message := case when nullif(trim(correction_reason), '') is null
        then 'El psicólogo solicitó una corrección del informe. La institución actualizará la información.'
        else 'El psicólogo solicitó corregir el informe: ' || trim(correction_reason)
      end;
    when 'visita_hogar_disponible' then
      notification_title := 'Informe aceptado por el psicólogo';
      notification_message := 'El psicólogo aceptó el informe de la visita inicial. El siguiente paso es coordinar la visita al hogar.';
    when 'evaluacion_hogar_pendiente' then
      notification_title := 'Visita al hogar realizada';
      notification_message := 'La visita al hogar se confirmó. Espera a que el psicólogo envíe la evaluación a la institución.';
    when 'evaluacion_hogar_revision' then
      notification_title := 'Evaluación enviada a la institución';
      notification_message := 'El psicólogo envió la evaluación del hogar. La institución revisará el resultado y te informará.';
    else
      -- Las citas, las decisiones institucionales, la entrega y el cierre
      -- ya generan su propia notificación desde sus flujos correspondientes.
      return new;
  end case;

  insert into public.family_notifications(family_id, related_family_id, category, title, message)
  values(new.family_id, new.family_id, 'sistema', notification_title, notification_message);
  return new;
end;
$$;

revoke all on function public.notify_family_child_case_stage() from public, anon, authenticated;
drop trigger if exists family_child_case_stage_notification on public.child_interest_cases;
create trigger family_child_case_stage_notification
  after insert or update of status on public.child_interest_cases
  for each row execute function public.notify_family_child_case_stage();


-- ============================================================================
-- Archivo fuente: family_appointment_notification_link.sql
-- ============================================================================

-- Add a trusted link from a psychologist's approval notice to the accepted family.
alter table public.family_notifications
  add column if not exists related_family_id uuid references public.profiles(id) on delete set null;

create or replace function public.notify_family_case_review()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status not in ('aprobada', 'rechazada')
    or (tg_op = 'UPDATE' and old.status is not distinct from new.status) then
    return new;
  end if;

  insert into public.family_notifications (family_id, category, title, message)
  values (
    new.family_id,
    'sistema',
    case when new.status = 'aprobada' then 'Familia aceptada' else 'Revisión del expediente' end,
    case when new.status = 'aprobada'
      then 'El administrador aceptó tu expediente. El psicólogo podrá agendar una cita.'
      else 'El administrador revisó tu expediente. Consulta tus documentos para ver qué debes actualizar.'
    end
  );

  if new.status = 'aprobada' then
    insert into public.family_notifications (family_id, related_family_id, category, title, message)
    select professional.id, new.family_id, 'sistema', 'Familia lista para evaluación',
      'El expediente de ' || family.full_name || ' fue aceptado por el administrador. Puedes agendarle una cita.'
    from public.profiles professional
    cross join public.profiles family
    where professional.account_type = 'profesional'
      and family.id = new.family_id;
  end if;
  return new;
end;
$$;

revoke all on function public.notify_family_case_review() from public, anon, authenticated;


-- ============================================================================
-- Archivo fuente: family_home_address.sql
-- ============================================================================

-- La familia registra la dirección del hogar para que el psicólogo asignado
-- pueda coordinar la visita. Ejecutar después de family_notifications.sql,
-- child_interest_workflow.sql y appointment_locations.sql.

alter table public.profiles add column if not exists home_address text;
grant update (home_address) on public.profiles to authenticated;

create or replace function public.psychologist_get_child_case_home_address(target_case_id uuid)
returns text
language plpgsql stable security definer set search_path = '' as $$
declare result_address text;
begin
  if not public.is_pathhome_psychologist() then
    raise exception 'Solo un psicólogo validado puede consultar esta dirección.' using errcode='42501';
  end if;
  select nullif(trim(p.home_address), '') into result_address
  from public.child_interest_cases c
  join public.profiles p on p.id=c.family_id
  where c.id=target_case_id and c.psychologist_id=auth.uid() and c.status='visita_hogar_disponible';
  if not found then raise exception 'El caso no está asignado a este psicólogo o ya cambió de etapa.' using errcode='42501'; end if;
  return result_address;
end; $$;
revoke all on function public.psychologist_get_child_case_home_address(uuid) from public,anon;
grant execute on function public.psychologist_get_child_case_home_address(uuid) to authenticated;

-- La dirección de la visita al hogar siempre procede del perfil familiar.
create or replace function public.child_case_schedule_appointment(target_case_id uuid, appointment_kind text, target_date date, target_time time, appointment_note text, target_location text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare c public.child_interest_cases%rowtype; result_id uuid; expected_status text; family_home_address text;
begin
  select * into c from public.child_interest_cases where id=target_case_id for update;
  if not found then raise exception 'Caso no encontrado.'; end if;
  if not ((appointment_kind='visita_inicial' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status in ('interes_recibido','cita_inicial_programada'))
    or (appointment_kind='visita_hogar' and c.psychologist_id=auth.uid() and public.is_pathhome_psychologist() and c.status='visita_hogar_disponible')
    or (appointment_kind='entrega' and c.institution_id=auth.uid() and public.is_pathhome_institution() and c.status='entrega_disponible')) then raise exception 'No tienes permiso para agendar esta cita en la etapa actual.' using errcode='42501'; end if;
  if target_date + target_time <= (now() at time zone 'America/Santo_Domingo') then raise exception 'La hora seleccionada ya pasó. Elige una hora futura.' using errcode='22007'; end if;
  if appointment_kind='visita_hogar' then
    select nullif(trim(p.home_address), '') into family_home_address from public.profiles p where p.id=c.family_id;
    if family_home_address is null then raise exception 'La familia debe registrar la dirección de su hogar antes de agendar la visita.' using errcode='23514'; end if;
    target_location := family_home_address;
  elsif nullif(trim(target_location),'') is null then
    raise exception 'Escribe la dirección de la cita.';
  end if;
  insert into public.family_appointments(family_id,psychologist_id,institution_id,organizer_id,child_interest_case_id,appointment_type,title,appointment_date,appointment_time,appointment_location,note)
  values(c.family_id,c.psychologist_id,c.institution_id,auth.uid(),c.id,appointment_kind,
    case appointment_kind when 'visita_inicial' then 'Visita inicial en la institución' when 'visita_hogar' then 'Visita al hogar' else 'Coordinación de entrega' end,
    target_date,target_time,trim(target_location),appointment_note)
  returning id into result_id;
  expected_status := case appointment_kind when 'visita_inicial' then 'cita_inicial_programada' when 'visita_hogar' then 'cita_hogar_programada' else 'cita_entrega_programada' end;
  update public.child_interest_cases set status=expected_status,updated_at=now() where id=c.id;
  if appointment_kind='visita_hogar' then
    insert into public.institution_notifications(institution_id,related_family_id,category,title,message) values(c.institution_id,c.family_id,'informe','Visita al hogar agendada','El psicólogo responsable programó la visita al hogar.');
  end if;
  return result_id;
end; $$;
revoke all on function public.child_case_schedule_appointment(uuid,text,date,time,text,text) from public,anon;
grant execute on function public.child_case_schedule_appointment(uuid,text,date,time,text,text) to authenticated;

create or replace function public.notify_assigned_psychologist_home_address()
returns trigger
language plpgsql security definer set search_path = '' as $$
declare linked_case record;
begin
  if new.home_address is null or nullif(trim(new.home_address), '') is null
    or old.home_address is not distinct from new.home_address then return new; end if;

  for linked_case in
    select c.id,c.psychologist_id,c.status
    from public.child_interest_cases c
    where c.family_id=new.id and c.psychologist_id is not null
      and c.status in ('visita_hogar_disponible','cita_hogar_programada')
  loop
    if linked_case.status='cita_hogar_programada' then
      perform set_config('pathhome.child_case_write','on',true);
      update public.family_appointments set appointment_location=trim(new.home_address)
      where child_interest_case_id=linked_case.id and appointment_type='visita_hogar' and attended_at is null;
    else
      insert into public.family_notifications(family_id,related_family_id,category,title,message)
      values(linked_case.psychologist_id,new.id,'sistema','Dirección del hogar disponible','La familia registró la dirección de su hogar. Ya puedes coordinar la visita.');
    end if;
  end loop;
  return new;
end; $$;
revoke all on function public.notify_assigned_psychologist_home_address() from public,anon,authenticated;
drop trigger if exists psychologist_notified_of_family_home_address on public.profiles;
create trigger psychologist_notified_of_family_home_address
  after update of home_address on public.profiles
  for each row execute function public.notify_assigned_psychologist_home_address();


-- ============================================================================
-- Archivo fuente: admin_activity_log.sql
-- ============================================================================

-- Registro de auditoría de cambios importantes. Ejecutar después de las
-- migraciones de PathHome, incluyendo admin_setup.sql.
create table if not exists public.activity_log (
  id bigint generated always as identity primary key,
  actor_id uuid,
  actor_name text not null,
  action text not null check (action in ('INSERT','UPDATE','DELETE')),
  entity text not null,
  entity_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.activity_log enable row level security;
revoke all on public.activity_log from anon, authenticated;

create or replace function public.capture_pathhome_activity()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  before_row jsonb := case when tg_op = 'INSERT' then '{}'::jsonb else to_jsonb(old) end;
  after_row jsonb := case when tg_op = 'DELETE' then '{}'::jsonb else to_jsonb(new) end;
  row_data jsonb;
  actor uuid := auth.uid();
  actor_label text;
  record_id text;
  safe_details jsonb := '{}'::jsonb;
  field_name text;
begin
  row_data := case when tg_op = 'DELETE' then before_row else after_row end;
  select p.full_name into actor_label from public.profiles p where p.id = actor;
  if actor_label is null then actor_label := case when actor is null then 'Sistema' else 'Usuario' end; end if;
  record_id := coalesce(row_data->>'id',row_data->>'family_id',row_data->>'user_id',row_data->>'case_id');

  foreach field_name in array array['status','account_type','document_type','appointment_date','appointment_time','appointment_type'] loop
    if after_row ? field_name and after_row->field_name is distinct from before_row->field_name then
      safe_details := safe_details || jsonb_build_object(field_name, after_row->field_name);
    elsif tg_op = 'DELETE' and before_row ? field_name then
      safe_details := safe_details || jsonb_build_object(field_name, before_row->field_name);
    end if;
  end loop;

  insert into public.activity_log(actor_id,actor_name,action,entity,entity_id,details)
  values(actor,actor_label,tg_op,tg_table_name,record_id,safe_details);
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;
revoke all on function public.capture_pathhome_activity() from public,anon,authenticated;

do $$
declare table_name text;
begin
  foreach table_name in array array[
    'verification_requests','profiles','family_cases','family_documents','family_applications',
    'family_appointments','family_psych_reports','institution_children','child_interest_cases','child_case_reports'
  ] loop
    if to_regclass('public.' || table_name) is not null then
      execute format('drop trigger if exists pathhome_activity_audit on public.%I',table_name);
      execute format('create trigger pathhome_activity_audit after insert or update or delete on public.%I for each row execute function public.capture_pathhome_activity()',table_name);
    end if;
  end loop;
end;
$$;

create or replace function public.admin_list_activity_log()
returns table(id bigint,actor_id uuid,actor_name text,actor_email text,action text,entity text,entity_id text,details jsonb,created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select l.id,l.actor_id,l.actor_name,u.email::text,l.action,l.entity,l.entity_id,l.details,l.created_at
  from public.activity_log l left join auth.users u on u.id=l.actor_id where public.is_pathhome_admin()
  order by l.created_at desc limit 500;
$$;
revoke all on function public.admin_list_activity_log() from public,anon;
grant execute on function public.admin_list_activity_log() to authenticated;


-- ============================================================================
-- Archivo fuente: admin_operational_reports.sql
-- ============================================================================

-- Datos para reportes operativos descargables desde el panel administrador.
-- Ejecutar después de las migraciones de solicitudes, expedientes, citas y casos.
create or replace function public.admin_get_operational_report()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if not public.is_pathhome_admin() then raise exception 'Solo un administrador puede generar este reporte.' using errcode='42501'; end if;
  select jsonb_build_object(
    'solicitudes', coalesce((select jsonb_agg(jsonb_build_object('Persona',p.full_name,'Correo',u.email,'Tipo',v.account_type,'Estado',v.status,'Fecha',v.created_at) order by v.created_at desc) from public.verification_requests v join public.profiles p on p.id=v.user_id join auth.users u on u.id=v.user_id),'[]'::jsonb),
    'documentos', coalesce((select jsonb_agg(jsonb_build_object('Familia',p.full_name,'Documento',d.document_type,'Archivo',d.name,'Fecha',d.created_at) order by d.created_at desc) from public.family_documents d join public.profiles p on p.id=d.family_id),'[]'::jsonb),
    'citas', coalesce((select jsonb_agg(jsonb_build_object('Familia',p.full_name,'Cita',a.title,'Tipo',a.appointment_type,'Fecha',a.appointment_date,'Hora',a.appointment_time,'Asistencia',case when a.attended_at is null then 'Pendiente' else 'Confirmada' end) order by a.appointment_date desc) from public.family_appointments a join public.profiles p on p.id=a.family_id),'[]'::jsonb),
    'procesos', coalesce((select jsonb_agg(x.item order by x.sort_date desc) from (
      select jsonb_build_object('Familia',p.full_name,'Proceso','Expediente familiar','Estado',c.status,'Fecha',coalesce(c.reviewed_at,c.created_at)) as item,coalesce(c.reviewed_at,c.created_at) as sort_date from public.family_cases c join public.profiles p on p.id=c.family_id
      union all
      select jsonb_build_object('Familia',p.full_name,'Proceso','Vinculación · '||child.name,'Estado',c.status,'Fecha',c.updated_at),c.updated_at from public.child_interest_cases c join public.profiles p on p.id=c.family_id join public.institution_children child on child.id=c.child_id
    ) x),'[]'::jsonb),
    'ninos', coalesce((select jsonb_agg(jsonb_build_object('Nombre',c.name,'Edad',c.age,'Género',c.gender,'Institución',c.institution_name,'Características',array_to_string(c.characteristics,', '),'Intereses',array_to_string(c.interests,', '),'Resumen',coalesce(c.summary,'Sin descripción'),'Publicado en catálogo','Sí','Fecha de registro',c.created_at) order by c.created_at desc)
      from public.institution_children c where not exists(select 1 from public.child_interest_cases x where x.child_id=c.id)),'[]'::jsonb),
    'entregados', coalesce((select jsonb_agg(jsonb_build_object('Niño',child.name,'Familia',family.full_name,'Institución',child.institution_name,'Estado','Entregado','Fecha de entrega',c.delivery_confirmed_at,'Proceso finalizado',case when c.status='finalizado' then 'Sí' else 'No' end) order by c.delivery_confirmed_at desc)
      from public.child_interest_cases c join public.institution_children child on child.id=c.child_id join public.profiles family on family.id=c.family_id
      where c.status in ('entrega_confirmada','finalizado') and c.delivery_confirmed_at is not null),'[]'::jsonb)
  ) into result;
  return result;
end;
$$;
revoke all on function public.admin_get_operational_report() from public,anon;
grant execute on function public.admin_get_operational_report() to authenticated;