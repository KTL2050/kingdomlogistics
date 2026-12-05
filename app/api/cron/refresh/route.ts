import { NextResponse } from "next/server";
import { createClient } from "@supabase/supabase-js";
import { timingSafeEqual } from "node:crypto";
import { syncShipmentTracking } from "@/lib/tracking-sync";

export const dynamic = "force-dynamic";

// Never runs unlocked: a missing or short secret refuses everything.
function authorised(req: Request) {
  const secret = process.env.CRON_SECRET;
  if (!secret || secret.length < 16) return false;
  const given = Buffer.from(req.headers.get("x-cron-secret") ?? "");
  const wanted = Buffer.from(secret);
  return given.length === wanted.length && timingSafeEqual(given, wanted);
}

// Signs in as the robot account, so every database rule still applies to it.
async function robotClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const email = process.env.TRACKER_ROBOT_EMAIL;
  const password = process.env.TRACKER_ROBOT_PASSWORD;
  if (!url || !anon || !email || !password) return { error: "The robot account isn't configured." };
  const supabase = createClient(url, anon, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error) return { error: `Robot sign-in failed: ${error.message}` };
  return { supabase };
}

export async function POST(req: Request) {
  if (!authorised(req)) return NextResponse.json({ error: "Not allowed." }, { status: 401 });

  const robot = await robotClient();
  if ("error" in robot) return NextResponse.json({ error: robot.error }, { status: 500 });
  const { supabase } = robot;

  const body = (await req.json().catch(() => ({}))) as { shipmentId?: string };

  // What the Refresh button refreshes today.
  const active = ["on_time", "delayed"];

  // No shipmentId: list what should be refreshed, across both countries.
  if (!body.shipmentId) {
    const { data, error } = await supabase
      .from("shipments")
      .select("id")
      .in("health", active)
      .not("tracking_reference", "is", null);
    if (error) return NextResponse.json({ error: error.message }, { status: 500 });
    return NextResponse.json({ targets: (data ?? []).map((s) => ({ id: s.id as string })) });
  }

  // One container. Everything is re-read from the database, never taken from the request.
  const { data: s } = await supabase
    .from("shipments")
    .select("id, container_number, country, health, tracking_reference, tracking_reference_type")
    .eq("id", body.shipmentId)
    .single();
  if (!s || !active.includes(s.health) || !s.tracking_reference || !s.tracking_reference_type) {
    return NextResponse.json({ skipped: true });
  }

  const result = await syncShipmentTracking(supabase, {
    shipmentId: s.id,
    containerNumber: s.container_number,
    reference: s.tracking_reference,
    referenceType: s.tracking_reference_type,
  });

  if ("error" in result) {
    // Admin-only alert, skipped if one for this container is already open.
    await supabase.rpc("raise_refresh_failure_alert", {
      p_container: s.container_number,
      p_country: s.country,
      p_message: result.error,
    });
    return NextResponse.json({ ok: false, error: result.error });
  }
  return NextResponse.json({ ok: true });
}
