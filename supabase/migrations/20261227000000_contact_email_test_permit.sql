begin;

-- A single optional permit restricts SMTP starts across all agencies while
-- the production test runs. A consumed or expired permit denies every start.
create table public.contact_email_test_permit (
  singleton boolean primary key default true check (singleton),
  agency_id uuid not null references public.agencies(id),
  actor_id uuid not null references auth.users(id),
  contact_id uuid not null,
  approved_payload jsonb not null,
  expires_at timestamptz not null,
  consumed_by uuid references public.contact_email_deliveries(id)
);
alter table public.contact_email_test_permit enable row level security;
revoke all on public.contact_email_test_permit from public, anon, authenticated, service_role;

create or replace function public.start_contact_email(p_id uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare
  permit public.contact_email_test_permit%rowtype;
  restricted boolean;
begin
  -- Keep installation/removal of the restriction serialized with SMTP starts.
  lock table public.contact_email_test_permit in share row exclusive mode;
  select * into permit from public.contact_email_test_permit where singleton;
  restricted := found;

  update public.contact_email_deliveries d set smtp_started_at=now()
    where d.id=p_id and d.state='pending' and d.smtp_started_at is null and d.lease_until>now()
      and exists(select 1 from public.agency_memberships m where m.agency_id=d.agency_id and m.user_id=d.actor_id)
      and exists(select 1 from public.agency_email_senders s where s.agency_id=d.agency_id and s.revision=d.sender_revision and s.enabled)
      and (not restricted or (
        permit.consumed_by is null and permit.expires_at > clock_timestamp()
        and d.agency_id=permit.agency_id and d.actor_id=permit.actor_id
        and d.venue_contact_id=permit.contact_id and not d.bcc_myself
        and d.payload=permit.approved_payload
      ));
  if not found then return false; end if;
  if restricted then
    update public.contact_email_test_permit set consumed_by=p_id where singleton;
  end if;
  return true;
end$$;
revoke all on function public.start_contact_email(uuid) from public, anon, authenticated;
grant execute on function public.start_contact_email(uuid) to service_role;
commit;
