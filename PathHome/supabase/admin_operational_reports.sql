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
