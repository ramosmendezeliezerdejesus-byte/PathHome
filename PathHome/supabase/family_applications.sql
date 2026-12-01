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
