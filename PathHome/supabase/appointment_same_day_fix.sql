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
