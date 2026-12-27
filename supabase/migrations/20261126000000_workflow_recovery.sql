-- Prepared only: do not apply outside an accepted coordinated release.
begin;
-- Status transitions and their operational follow-up are a single transaction,
-- irrespective of which editor/API performs the update. Repeating the same status is a no-op.
create function public.record_gig_status_workflow() returns trigger
language plpgsql security definer set search_path='' as $$
declare actor uuid:=coalesce(auth.uid(),new.created_by); event_id uuid; happened timestamptz:=now(); kind text;
begin
 if old.status is not distinct from new.status or new.status not in ('cancelled','confirmed') then return new;end if;
 kind:='gig.'||new.status;
 insert into public.workflow_events(agency_id,event_type,entity_type,entity_id,actor_user_id,occurred_at,metadata)
 values(new.agency_id,kind,'gig',new.id,actor,happened,jsonb_build_object('previous_status',old.status,'next_status',new.status,'title',new.title,'artist_id',new.artist_id,'venue_id',new.venue_id,'starts_at',new.starts_at)) returning id into event_id;
 insert into public.activity_log(agency_id,entity_type,entity_id,activity_type,summary,created_by,metadata)
 values(new.agency_id,'gig',new.id,'system',case when new.status='cancelled' then 'Gig cancelled.' else 'Gig confirmed.' end,actor,jsonb_build_object('event_type',kind,'occurred_at',happened,'workflow_event_id',event_id));
 insert into public.activity_log(agency_id,entity_type,entity_id,activity_type,summary,notes,due_at,assigned_to,created_by,metadata)
 values(new.agency_id,'gig',new.id,'task',case when new.status='cancelled' then 'Notify relevant parties about gig cancellation' else 'Confirm all parties have final gig details' end,
 case when new.status='cancelled' then 'Confirm that artist, venue and any relevant contacts have been informed.' else 'Check that the artist, venue and relevant contacts have the final confirmed gig details.' end,
 happened,actor,actor,jsonb_build_object('event_type',kind,'occurred_at',happened,'workflow_event_id',event_id));
 return new;
end$$;
revoke all on function public.record_gig_status_workflow() from public,anon,authenticated;
create trigger record_gig_status_workflow after update of status on public.gigs for each row execute function public.record_gig_status_workflow();
-- Old tabs must not replay the former browser workflow after the database trigger.
create policy workflow_atomic_events_only on public.workflow_events as restrictive for insert to authenticated
 with check(event_type not in ('gig.confirmed','gig.cancelled','task.escalated'));

create table public.task_operation_receipts(
 id uuid primary key, agency_id uuid not null references public.agencies(id), task_id uuid not null,
 actor_id uuid not null references auth.users(id), action text not null, expected jsonb not null,
 changes jsonb not null, created_at timestamptz not null default now()
);
alter table public.task_operation_receipts enable row level security;
revoke all on public.task_operation_receipts from public,anon,authenticated,service_role;

create function public.apply_task_operation(p_agency uuid,p_task uuid,p_action text,p_request uuid default null,p_expected jsonb default '{}'::jsonb,p_changes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); t public.activity_log; receipt public.task_operation_receipts; event_id uuid; happened timestamptz:=now();
 expected_task public.activity_log; next_due timestamptz; assignee uuid; escalate boolean:=false; declined boolean:=false; note text; event_meta jsonb;
begin
 if actor is null or not exists(select 1 from public.agency_memberships where agency_id=p_agency and user_id=actor) then raise exception 'Agency access required' using errcode='42501';end if;
 if p_action is null or p_action not in ('auto_escalate','edit','complete') or p_expected is null or p_changes is null or jsonb_typeof(p_expected)<>'object' or jsonb_typeof(p_changes)<>'object' then raise exception 'Invalid task operation' using errcode='22023';end if;
 if p_action<>'auto_escalate' then
  if p_request is null then raise exception 'Request ID required' using errcode='22023';end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request::text,5));
  select * into receipt from public.task_operation_receipts where id=p_request;
  if found then
   if receipt.actor_id<>actor or receipt.agency_id<>p_agency or receipt.task_id<>p_task or receipt.action<>p_action or receipt.expected<>p_expected or receipt.changes<>p_changes then raise exception 'Task request changed; reload before trying again' using errcode='40001';end if;
   return jsonb_build_object('id',p_task,'changed',false,'replayed',true);
  end if;
 end if;
 select * into t from public.activity_log where id=p_task and agency_id=p_agency and activity_type='task' for update;
 if not found then raise exception 'Task unavailable; reload the tasks' using errcode='42501';end if;
 if t.entity_type='gig' and exists(select 1 from public.gigs where id=t.entity_id and agency_id=p_agency and archived_at is not null) then raise exception 'Archived gig tasks are read-only' using errcode='55000';end if;

 if p_action='auto_escalate' then
  if t.completed_at is not null or t.escalation_level='overdue_7_days' or t.due_at is null or floor(extract(epoch from happened-t.due_at)/86400)<=7 then return jsonb_build_object('id',t.id,'changed',false);end if;
  -- Compare parsed instants: browser ISO strings and PostgreSQL JSON use different formatting.
  begin declined:=date_trunc('milliseconds',(t.metadata->>'manual_escalation_declined_for_due_at')::timestamptz)=date_trunc('milliseconds',t.due_at);exception when invalid_datetime_format or datetime_field_overflow then declined:=false;end;
  if coalesce(declined,false) then return jsonb_build_object('id',t.id,'changed',false);end if;
  escalate:=true;
 else
  -- Completion retries after a reload must not overwrite notes or completion time.
  if p_action='complete' and t.completed_at is not null then return jsonb_build_object('id',t.id,'changed',false);end if;
  expected_task:=jsonb_populate_record(null::public.activity_log,p_expected);
  if row(t.summary,t.notes,t.due_at,t.assigned_to,t.completed_at,t.escalated_at,t.metadata) is distinct from row(expected_task.summary,expected_task.notes,expected_task.due_at,expected_task.assigned_to,expected_task.completed_at,expected_task.escalated_at,expected_task.metadata) then raise exception 'This task changed. Reload the tasks before trying again; your edit was not saved' using errcode='40001';end if;
  if p_action='edit' then
   if t.completed_at is not null or nullif(btrim(p_changes->>'summary'),'') is null or (p_changes - array['summary','notes','due_at','assigned_to','escalate','decline'])<>'{}'::jsonb then raise exception 'Check the task summary and edit fields' using errcode='22023';end if;
   next_due:=(p_changes->>'due_at')::timestamptz;assignee:=(p_changes->>'assigned_to')::uuid;
   if assignee is not null and not exists(select 1 from public.agency_memberships where agency_id=p_agency and user_id=assignee) then raise exception 'Assign the task to a member of this agency' using errcode='22023';end if;
   update public.activity_log set summary=btrim(p_changes->>'summary'),notes=nullif(btrim(p_changes->>'notes'),''),due_at=next_due,assigned_to=assignee,
    metadata=t.metadata||jsonb_build_object('manual_escalation_declined_for_due_at',case when coalesce((p_changes->>'decline')::boolean,false) then next_due else null end),
    escalated_at=case when next_due is null or next_due>=date_trunc('day',happened)-interval '7 days' then null else t.escalated_at end,
    escalation_level=case when next_due is null or next_due>=date_trunc('day',happened)-interval '7 days' then null else t.escalation_level end,
    escalation_workflow_event_id=case when next_due is null or next_due>=date_trunc('day',happened)-interval '7 days' then null else t.escalation_workflow_event_id end where id=t.id returning * into t;
   escalate:=coalesce((p_changes->>'escalate')::boolean,false) and t.escalation_level is distinct from 'overdue_7_days';
   if escalate and (next_due is null or next_due>=date_trunc('day',happened)-interval '7 days') then raise exception 'Only overdue tasks can be escalated' using errcode='22023';end if;
  else
   if (p_changes - 'completion_note')<>'{}'::jsonb then raise exception 'Invalid completion fields' using errcode='22023';end if;
   note:=nullif(btrim(p_changes->>'completion_note'),'');
   update public.activity_log set completed_at=happened,notes=case when note is null then t.notes else 'Completed '||to_char(happened,'DD/MM/YYYY')||E'\n--------------------------------\n'||note||case when nullif(btrim(t.notes),'') is null then '' else E'\n\n--------------------------------\nOriginal task notes:\n'||t.notes end end,
    metadata=t.metadata||jsonb_build_object('completed_by',actor) where id=t.id;
  end if;
 end if;
 if escalate then
  -- Recover a legacy partial escalation for the same task/due date instead of skipping it forever.
  select id into event_id from public.workflow_events where agency_id=p_agency and event_type='task.escalated' and metadata->>'original_task_id'=t.id::text
   and metadata->>'due_at' in (t.due_at::text,to_jsonb(t.due_at)#>>'{}',to_char(t.due_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')) order by occurred_at desc limit 1;
  event_meta:=jsonb_build_object('original_task_id',t.id,'original_task_summary',t.summary,'original_entity_type',t.entity_type,'original_entity_id',t.entity_id,'assigned_to',t.assigned_to,'due_at',t.due_at,'created_at',t.created_at,'escalation_reason',case when p_action='auto_escalate' then 'Task is more than 7 days overdue.' else 'User confirmed manual escalation during task edit.' end);
  if event_id is null then
   insert into public.workflow_events(agency_id,event_type,entity_type,entity_id,actor_user_id,occurred_at,metadata) values(p_agency,'task.escalated','task',t.id,actor,happened,event_meta) returning id into event_id;
  end if;
  if not exists(select 1 from public.activity_log where agency_id=p_agency and activity_type='system' and metadata->>'workflow_event_id'=event_id::text and metadata->>'event_type'='task.escalated') then
   insert into public.activity_log(agency_id,entity_type,entity_id,activity_type,summary,created_by,metadata) values(p_agency,t.entity_type,t.entity_id,'system','Task escalated: '||t.summary||'.',actor,event_meta||jsonb_build_object('event_type','task.escalated','occurred_at',happened,'workflow_event_id',event_id));
  end if;
  update public.activity_log set escalated_at=happened,escalation_level='overdue_7_days',escalation_workflow_event_id=event_id where id=t.id;
 end if;
 if p_action<>'auto_escalate' then insert into public.task_operation_receipts(id,agency_id,task_id,actor_id,action,expected,changes) values(p_request,p_agency,p_task,actor,p_action,p_expected,p_changes);end if;
 return jsonb_build_object('id',t.id,'changed',true,'escalated',escalate,'eventId',event_id,'escalatedAt',case when escalate then happened else null end);
end$$;
revoke all on function public.apply_task_operation(uuid,uuid,text,uuid,jsonb,jsonb) from public,anon;
grant execute on function public.apply_task_operation(uuid,uuid,text,uuid,jsonb,jsonb) to authenticated;
commit;
