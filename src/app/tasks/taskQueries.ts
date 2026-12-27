import { supabase } from "@/lib/supabaseClient";

import type {
  AgencyMemberLookupRow,
  ArtistLookupRow,
  GigLookupRow,
  TaskOwnerFilter,
  TaskRow,
  VenueLookupRow,
} from "./taskTypes";

import {
  isAgencyOwnerFilter,
  isMineOwnerFilter,
  canUseManagerTaskView,
} from "./taskFilters";

import {
  shouldEscalateOverdueTask,
} from "./taskWorkflow";

export async function getSignedInUser() {
  return supabase.auth.getUser();
}

export async function fetchOpenTasks(agencyId: string, ownerFilter: TaskOwnerFilter, userId: string) {
  let taskQuery = supabase
    .from("task_status_view")
    .select(
      "id, agency_id, entity_type, entity_id, summary, notes, due_at, completed_at, created_at, assigned_to, metadata, escalated_at, escalation_level, escalation_workflow_event_id, is_overdue, is_due_today, is_due_soon, is_escalated, overdue_days"
    )
    .eq("agency_id", agencyId)
    .is("completed_at", null)
    .order("due_at", { ascending: true, nullsFirst: false })
    .order("created_at", { ascending: false })
    .limit(200);

  if (isMineOwnerFilter(ownerFilter)) {
    taskQuery = taskQuery.eq("assigned_to", userId);
  } else if (!isAgencyOwnerFilter(ownerFilter)) {
    taskQuery = taskQuery.eq("assigned_to", ownerFilter);
  }

  const { data, error } = await taskQuery;

  return {
    data: data as TaskRow[] | null,
    error,
  };
}

export async function fetchAgencyMembersForTasks(agencyId: string, currentUserId: string) {
  const { data: membershipRows, error: membershipError } = await supabase
    .from("agency_memberships")
    .select("user_id, role")
    .eq("agency_id", agencyId);

  if (membershipError || !membershipRows) {
    if (membershipError) {
      console.warn("Failed to load agency memberships for task filters:", membershipError.message);
    }

    const {
      data: { user },
    } = await supabase.auth.getUser();

    return {
      members: [
        {
          user_id: currentUserId,
          display_name: user?.email ?? "Me",
          role: null,
        },
      ] as AgencyMemberLookupRow[],
      canManageAgencyTasks: false,
    };
  }

  const userIds = Array.from(
    new Set(
      membershipRows
        .map((membership) => membership.user_id as string | null)
        .filter((userId): userId is string => Boolean(userId))
    )
  );

  if (!userIds.includes(currentUserId)) {
    userIds.unshift(currentUserId);
  }

  const roleByUserId = new Map(
    (membershipRows ?? []).map((membership) => [
      membership.user_id as string,
      membership.role as string | null,
    ])
  );

  const currentUserRole = roleByUserId.get(currentUserId) ?? null;
  const canManageAgencyTasks = canUseManagerTaskView(currentUserRole);

  const { data: profileRows, error: profileError } = await supabase
    .from("profiles")
    .select("id, full_name")
    .in("id", userIds);

  if (profileError) {
    console.warn("Failed to load task assignee profiles:", profileError.message);
  }

  const profileById = new Map(
    (profileRows ?? []).map((profile) => [
      profile.id as string,
      {
        full_name: profile.full_name as string | null,
      },
    ])
  );

  const {
    data: { user },
  } = await supabase.auth.getUser();

  const members = userIds
    .map((userId) => {
      const profile = profileById.get(userId);
      const displayName =
        profile?.full_name?.trim() ||
        (userId === currentUserId ? user?.email ?? "Me" : "Unknown agent");

      return {
        user_id: userId,
        display_name: userId === currentUserId ? `${displayName} (me)` : displayName,
        role: roleByUserId.get(userId) ?? null,
      };
    })
    .sort((a, b) => {
      if (a.user_id === currentUserId) return -1;
      if (b.user_id === currentUserId) return 1;
      return a.display_name.localeCompare(b.display_name);
    });

  return { members, canManageAgencyTasks };
}

export async function fetchTaskEntityLabels(loadedTasks: TaskRow[], agencyId: string) {
  const artistIds = loadedTasks
    .filter((task) => task.entity_type === "artist")
    .map((task) => task.entity_id);

  const venueIds = loadedTasks
    .filter((task) => task.entity_type === "venue")
    .map((task) => task.entity_id);

  const gigIds = loadedTasks
    .filter((task) => task.entity_type === "gig")
    .map((task) => task.entity_id);

  const [artistResult, venueResult, gigResult] = await Promise.all([
    artistIds.length > 0
      ? supabase.from("artists").select("id, name").eq("agency_id", agencyId).in("id", artistIds)
      : Promise.resolve({ data: [], error: null }),
    venueIds.length > 0
      ? supabase.from("venues").select("id, name").eq("agency_id", agencyId).in("id", venueIds)
      : Promise.resolve({ data: [], error: null }),
    gigIds.length > 0
      ? supabase
          .from("gigs")
          .select("id, title, artists:artists!gigs_artist_id_fkey(name)")
          .eq("agency_id", agencyId)
          .in("id", gigIds)
      : Promise.resolve({ data: [], error: null }),
  ]);

  if (artistResult.error) console.warn("Failed to load artist task labels:", artistResult.error.message);
  if (venueResult.error) console.warn("Failed to load venue task labels:", venueResult.error.message);
  if (gigResult.error) console.warn("Failed to load gig task labels:", gigResult.error.message);

  const labels: Record<string, string> = {};

  for (const artist of (artistResult.data ?? []) as ArtistLookupRow[]) {
    labels[`artist:${artist.id}`] = artist.name;
  }

  for (const venue of (venueResult.data ?? []) as VenueLookupRow[]) {
    labels[`venue:${venue.id}`] = venue.name;
  }

  for (const gig of (gigResult.data ?? []) as unknown as GigLookupRow[]) {
    labels[`gig:${gig.id}`] = gig.title?.trim() || gig.artists?.name || "Untitled gig";
  }

  return labels;
}

function taskSnapshot(task: TaskRow) {
  return { summary: task.summary, notes: task.notes, due_at: task.due_at, assigned_to: task.assigned_to,
    completed_at: task.completed_at, escalated_at: task.escalated_at, metadata: task.metadata ?? {} };
}
const attempts = new Map<string, { signature: string; id: string }>();
async function taskOperation(task: TaskRow, action: string, changes: Record<string, unknown> = {}) {
  const expected = taskSnapshot(task);
  const signature = JSON.stringify({ expected, changes });
  const key = `${task.agency_id}:${task.id}:${action}`;
  const previous = attempts.get(key);
  const id = previous?.signature === signature ? previous.id : crypto.randomUUID();
  attempts.set(key, { signature, id });
  try {
    const { data, error } = await supabase.rpc("apply_task_operation", {
      p_agency: task.agency_id, p_task: task.id, p_action: action, p_request: id, p_expected: expected, p_changes: changes,
    }).abortSignal(AbortSignal.timeout(20_000));
    if (error) return { data: null, error: { message: error.code === "40001" ? "This task changed. Reload the tasks before trying again; your edit was not saved." : "The task operation was not confirmed. Retry the same action or reload the tasks to check its result." } };
    if (data?.id !== task.id || typeof data.changed !== "boolean") return { data: null, error: { message: "The task operation was not confirmed. Reload the tasks before continuing." } };
    // Keep the request ID so an unchanged retry is safe after a lost response.
    return { data: [data], error: null };
  } catch {
    return { data: null, error: { message: "The task operation was not confirmed. Retry the same action or reload the tasks to check its result." } };
  }
}

export async function escalateOverdueTasks(loadedTasks: TaskRow[], agencyId: string) {
  let escalatedCount = 0;
  let failedCount = 0;
  for (const task of loadedTasks.filter(shouldEscalateOverdueTask)) {
    try {
      const { data, error } = await supabase.rpc("apply_task_operation", {
        p_agency: agencyId, p_task: task.id, p_action: "auto_escalate",
      }).abortSignal(AbortSignal.timeout(20_000));
      if (error || data?.id !== task.id || typeof data.changed !== "boolean") { failedCount++; continue; }
      if (data.escalated) {
        escalatedCount++;
      }
    } catch { failedCount++; }
  }
  return { escalatedCount, failedCount };
}

export async function completeTask(task: TaskRow, completionNote: string) {
  return taskOperation(task, "complete", { completion_note: completionNote });
}

export async function updateTask(task: TaskRow, changes: Record<string, unknown>) {
  return taskOperation(task, "edit", changes);
}

export async function deleteTask(task: TaskRow) {
  return supabase
    .from("activity_log")
    .delete()
    .eq("id", task.id)
    .eq("agency_id", task.agency_id)
    .select("id");
}
