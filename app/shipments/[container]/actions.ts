"use server";

import { revalidatePath } from "next/cache";
import { createServerSupabaseClient } from "@/lib/supabase/server";
import { syncShipmentTracking, type TrackingParams } from "@/lib/tracking-sync";
import { getCurrentUser, getShipments } from "@/lib/data";

export async function syncTracking(
  params: TrackingParams
): Promise<{ success: true } | { error: string }> {
  const supabase = await createServerSupabaseClient();
  if (!supabase) return { error: "Supabase isn't configured." };
  const result = await syncShipmentTracking(supabase, params);
  if ("success" in result) {
    revalidatePath(`/shipments/${params.containerNumber}`);
    revalidatePath("/");
    revalidatePath("/overview");
    revalidatePath("/alerts");
  }
  return result;
}

export async function refreshActiveTracking(): Promise<{
  attempted: number;
  refreshed: number;
  failed: number;
  errors: string[];
}> {
  const user = await getCurrentUser();
  if (!user || user.role === "Viewer") {
    return { attempted: 0, refreshed: 0, failed: 0, errors: ["Not authorized."] };
  }

  const supabase = await createServerSupabaseClient();
  if (!supabase) {
    return { attempted: 0, refreshed: 0, failed: 0, errors: ["Supabase isn't configured."] };
  }

  const shipments = await getShipments();
  const targets = shipments.filter(
    (s) =>
      (s.health === "on_time" || s.health === "delayed") &&
      s.trackingReference &&
      s.trackingReferenceType
  );

  const results = await Promise.allSettled(
    targets.map((s) =>
      syncShipmentTracking(supabase, {
        shipmentId: s.id,
        containerNumber: s.containerNumber,
        reference: s.trackingReference!,
        referenceType: s.trackingReferenceType!,
      })
    )
  );

  const errors: string[] = [];
  let refreshed = 0;
  results.forEach((r, i) => {
    if (r.status === "fulfilled" && "success" in r.value) {
      refreshed++;
    } else {
      const message = r.status === "fulfilled" && "error" in r.value ? r.value.error : "Unexpected error.";
      errors.push(`${targets[i].containerNumber}: ${message}`);
    }
  });

  targets.forEach((s) => revalidatePath(`/shipments/${s.containerNumber}`));
  if (refreshed > 0) {
    revalidatePath("/");
    revalidatePath("/overview");
    revalidatePath("/alerts");
  }

  return { attempted: targets.length, refreshed, failed: targets.length - refreshed, errors };
}