-- PERTINEO: hasta ocho invitados pueden subir al escenario de un directo.
-- Las solicitudes, invitaciones y aprobaciones se validan y serializan en PostgreSQL.
-- Nadie que no pertenezca al grupo puede solicitar, ser invitado o participar.

create table if not exists public.group_live_participants (
  id uuid primary key default gen_random_uuid(),
  stream_id uuid not null,
  group_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  invited_by uuid references auth.users(id) on delete set null,
  status text not null check (status in ('pending','invited','accepted','rejected','declined','left')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (stream_id, user_id),
  foreign key (stream_id, group_id)
    references public.group_live_streams(id, group_id) on delete cascade
);

create index if not exists group_live_participants_stream_status_idx
  on public.group_live_participants(stream_id, status, updated_at);

create index if not exists group_live_participants_user_status_idx
  on public.group_live_participants(user_id, status, updated_at desc);

alter table public.group_live_participants enable row level security;
revoke all on public.group_live_participants from public, anon, authenticated;

-- Esta función serializa las reservas bloqueando la fila del directo.
-- Las plazas invitadas también se reservan, evitando sobreventa de las ocho plazas.
create or replace function public.manage_group_live_participant(
  p_stream_id uuid,
  p_target_user_id uuid,
  p_action text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_group_id uuid;
  v_host_id uuid;
  v_stream_status text;
  v_current_status text;
  v_active_count integer;
  v_target uuid;
  v_row public.group_live_participants%rowtype;
  v_username text;
begin
  if v_user_id is null then
    return jsonb_build_object('ok',false,'status',401,'error','Inicia sesión para participar.');
  end if;

  select s.group_id, s.host_id, s.status
    into v_group_id, v_host_id, v_stream_status
    from public.group_live_streams s
    where s.id = p_stream_id
    for update;

  if v_group_id is null or v_stream_status <> 'live' then
    return jsonb_build_object('ok',false,'status',404,'error','El directo ya no está disponible.');
  end if;

  if not exists (
    select 1 from public.group_memberships m
    where m.group_id = v_group_id and m.user_id = v_user_id
  ) then
    return jsonb_build_object('ok',false,'status',403,'error','Solo los miembros del grupo pueden participar.');
  end if;

  v_target := coalesce(p_target_user_id, v_user_id);

  if p_action in ('request','accept','decline','leave') and v_target <> v_user_id then
    return jsonb_build_object('ok',false,'status',403,'error','No puedes cambiar la participación de otra persona.');
  end if;

  if p_action in ('invite','approve','reject') and v_user_id <> v_host_id then
    return jsonb_build_object('ok',false,'status',403,'error','Solo el anfitrión puede gestionar las invitaciones.');
  end if;

  if p_action = 'request' then
    if v_target = v_host_id then
      return jsonb_build_object('ok',false,'status',400,'error','El anfitrión ya está en el escenario.');
    end if;
    insert into public.group_live_participants(stream_id,group_id,user_id,status)
      values (p_stream_id,v_group_id,v_user_id,'pending')
      on conflict (stream_id,user_id) do update
        set status = 'pending', invited_by = null, updated_at = now()
        where public.group_live_participants.status in ('rejected','declined','left');

  elsif p_action = 'invite' then
    if v_target = v_host_id or not exists (
      select 1 from public.group_memberships m
      where m.group_id = v_group_id and m.user_id = v_target
    ) then
      return jsonb_build_object('ok',false,'status',403,'error','Solo puedes invitar a miembros de este grupo.');
    end if;
    select p.status into v_current_status
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.user_id = v_target;
    select count(*) into v_active_count
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.status in ('invited','accepted');
    if coalesce(v_current_status,'') not in ('invited','accepted') and v_active_count >= 8 then
      return jsonb_build_object('ok',false,'status',409,'error','El escenario ya tiene sus ocho plazas de invitado ocupadas o reservadas.');
    end if;
    insert into public.group_live_participants(stream_id,group_id,user_id,invited_by,status)
      values (p_stream_id,v_group_id,v_target,v_user_id,'invited')
      on conflict (stream_id,user_id) do update
        set status = 'invited', invited_by = v_user_id, updated_at = now()
        where public.group_live_participants.status not in ('invited','accepted');

  elsif p_action = 'approve' then
    select p.status into v_current_status
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.user_id = v_target;
    if v_current_status is distinct from 'pending' then
      return jsonb_build_object('ok',false,'status',404,'error','La solicitud ya no está pendiente.');
    end if;
    select count(*) into v_active_count
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.status in ('invited','accepted');
    if v_active_count >= 8 then
      return jsonb_build_object('ok',false,'status',409,'error','El escenario ya tiene sus ocho plazas ocupadas o reservadas.');
    end if;
    update public.group_live_participants
      set status = 'accepted', updated_at = now()
      where stream_id = p_stream_id and user_id = v_target and status = 'pending';

  elsif p_action = 'reject' then
    update public.group_live_participants
      set status = 'rejected', updated_at = now()
      where stream_id = p_stream_id and user_id = v_target and status = 'pending';
    if not found then
      return jsonb_build_object('ok',false,'status',404,'error','La solicitud ya no está pendiente.');
    end if;

  elsif p_action = 'accept' then
    update public.group_live_participants
      set status = 'accepted', updated_at = now()
      where stream_id = p_stream_id and user_id = v_user_id and status = 'invited';
    if not found then
      return jsonb_build_object('ok',false,'status',404,'error','No tienes una invitación pendiente para este directo.');
    end if;

  elsif p_action = 'decline' then
    update public.group_live_participants
      set status = 'declined', updated_at = now()
      where stream_id = p_stream_id and user_id = v_user_id and status = 'invited';
    if not found then
      return jsonb_build_object('ok',false,'status',404,'error','No tienes una invitación pendiente para rechazar.');
    end if;

  elsif p_action = 'leave' then
    update public.group_live_participants
      set status = 'left', updated_at = now()
      where stream_id = p_stream_id and user_id = v_user_id and status = 'accepted';
    if not found then
      return jsonb_build_object('ok',false,'status',409,'error','No estás participando en el escenario.');
    end if;
  else
    return jsonb_build_object('ok',false,'status',400,'error','La acción de participación no es válida.');
  end if;

  select p.* into v_row
    from public.group_live_participants p
    where p.stream_id = p_stream_id and p.user_id = v_target;
  select coalesce(pr.username,'Miembro') into v_username
    from public.profiles pr where pr.user_id = v_target;

  return jsonb_build_object(
    'ok',true,
    'participant',jsonb_build_object(
      'user_id',v_target,
      'username',coalesce(v_username,'Miembro'),
      'status',coalesce(v_row.status,'viewer'),
      'is_host',v_target = v_host_id,
      'updated_at',coalesce(v_row.updated_at,now())
    )
  );
end;
$$;

revoke all on function public.manage_group_live_participant(uuid,uuid,text) from public, anon;
grant execute on function public.manage_group_live_participant(uuid,uuid,text) to authenticated;

create or replace function public.list_group_live_participants(p_stream_id uuid)
returns table (
  user_id uuid,
  username text,
  status text,
  is_host boolean,
  updated_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare v_group_id uuid; v_host_id uuid;
begin
  select s.group_id,s.host_id into v_group_id,v_host_id
    from public.group_live_streams s
    where s.id = p_stream_id and s.status = 'live';
  if v_group_id is null or not exists (
    select 1 from public.group_memberships m
    where m.group_id = v_group_id and m.user_id = auth.uid()
  ) then
    raise exception 'Directo no disponible para este miembro' using errcode = '42501';
  end if;
  return query
    select v_host_id,coalesce(h.username,'Miembro'),'accepted'::text,true,now()
      from public.profiles h where h.user_id = v_host_id
    union all
    select p.user_id,coalesce(pr.username,'Miembro'),p.status,false,p.updated_at
      from public.group_live_participants p
      left join public.profiles pr on pr.user_id = p.user_id
      where p.stream_id = p_stream_id
        and p.status in ('pending','invited','accepted')
    order by 4 desc, 5 asc;
end;
$$;

revoke all on function public.list_group_live_participants(uuid) from public, anon;
grant execute on function public.list_group_live_participants(uuid) to authenticated;

create or replace function public.list_my_group_live_streams()
returns table (
  id uuid,
  group_id uuid,
  host_id uuid,
  title text,
  room_name text,
  status text,
  started_at timestamptz,
  host_heartbeat_at timestamptz,
  participant_status text
)
language sql
security definer
set search_path = ''
as $$
  select s.id,s.group_id,s.host_id,s.title,s.room_name,s.status,s.started_at,s.host_heartbeat_at,
    coalesce(p.status,'viewer') as participant_status
  from public.group_live_streams s
  join public.group_memberships m
    on m.group_id = s.group_id and m.user_id = (select auth.uid())
  left join public.group_live_participants p
    on p.stream_id = s.id and p.user_id = (select auth.uid())
  where s.status = 'live'
    and s.host_heartbeat_at >= now() - interval '60 seconds'
  order by s.started_at desc
  limit 50;
$$;

revoke all on function public.list_my_group_live_streams() from public, anon;
grant execute on function public.list_my_group_live_streams() to authenticated;
