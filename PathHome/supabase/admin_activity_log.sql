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
