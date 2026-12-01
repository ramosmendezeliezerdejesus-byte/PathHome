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
