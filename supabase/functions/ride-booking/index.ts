import { createClient } from "npm:@supabase/supabase-js@2.57.0";
import { calculateSharedAutoRoute, type SharedAutoLeg, type SharedAutoRoute } from "../_shared/shared-auto-routing.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

type Json = Record<string, unknown>;
type PointInput = { longitude: number; latitude: number; address: string };

function reply(status: number, body: Json) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}
function error(status: number, code: string, message: string) {
  return reply(status, { error: { code, message } });
}
function validPoint(value: unknown): value is PointInput {
  if (!value || typeof value !== "object") return false;
  const p = value as Record<string, unknown>;
  return typeof p.longitude === "number" && Number.isFinite(p.longitude) &&
    typeof p.latitude === "number" && Number.isFinite(p.latitude) &&
    p.longitude >= 68 && p.longitude <= 98 && p.latitude >= 6 && p.latitude <= 38 &&
    typeof p.address === "string" && p.address.trim().length > 2 && p.address.length <= 500;
}
function secureOtp(): string {
  const bytes = new Uint32Array(1);
  crypto.getRandomValues(bytes);
  return String(bytes[0] % 10_000).padStart(4, "0");
}
async function sha256Hex(value: string): Promise<string> {
  const bytes = new TextEncoder().encode(value);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}



async function getNearbyDriverAvailability(
  db: any,
  pincodeId: number,
  vehicleCategoryId: number,
): Promise<{ available_count: number; checked_at: string }> {
  const cutoff = new Date(Date.now() - 120_000).toISOString();
  const { data: drivers, error: driverError } = await db
    .from("driver_profiles")
    .select("user_id")
    .eq("verification_status", "approved")
    .eq("availability_status", "online")
    .eq("vehicle_category_id", vehicleCategoryId)
    .eq("active_pincode_id", pincodeId)
    .limit(250);
  if (driverError) throw driverError;
  const driverIds = [...new Set((drivers ?? [])
    .map((row: { user_id?: string }) => row.user_id)
    .filter((id: unknown): id is string => typeof id === "string"))];
  if (!driverIds.length) {
    return { available_count: 0, checked_at: new Date().toISOString() };
  }

  const { data: locations, error: locationError } = await db
    .from("driver_locations")
    .select("driver_id,recorded_at")
    .in("driver_id", driverIds)
    .gte("recorded_at", cutoff)
    .limit(250);
  if (locationError) throw locationError;
  const freshDrivers = new Set((locations ?? [])
    .map((row: { driver_id?: string }) => row.driver_id)
    .filter((id: unknown): id is string => typeof id === "string"));
  return {
    available_count: freshDrivers.size,
    checked_at: new Date().toISOString(),
  };
}

async function notifyUsers(
  url: string,
  serviceKey: string,
  userIds: string[],
  appRole: "customer" | "driver" | "admin",
  title: string,
  message: string,
  data: Record<string, string>,
) {
  const recipients = [...new Set(userIds)].filter((id) => /^[0-9a-f-]{36}$/i.test(id));
  if (!recipients.length) return;
  try {
    const result = await fetch(`${url}/functions/v1/send-push`, {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${serviceKey}`,
        "apikey": serviceKey,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        userIds: recipients,
        appRole,
        title,
        body: message,
        data,
      }),
      signal: AbortSignal.timeout(10000),
    });
    if (!result.ok) console.warn("Push notification was not delivered", result.status);
  } catch (cause) {
    console.warn("Push notification request failed", String(cause));
  }
}

async function notifyOfferedDrivers(db: any, url: string, serviceKey: string, rideId: string) {
  const { data: offers } = await db.from("ride_offers")
    .select("id,driver_id,expires_at")
    .eq("ride_id", rideId)
    .eq("status", "pending");
  const { data: ride } = await db.from("rides")
    .select("pickup_address,destination_address,estimated_fare,estimated_distance_m,estimated_duration_s,vehicle_category_id,currency")
    .eq("id", rideId)
    .maybeSingle();
  if (ride && offers?.length) {
    const { data: category } = await db.from("vehicle_categories")
      .select("name").eq("id", ride.vehicle_category_id).maybeSingle();
    const distance = Number(ride.estimated_distance_m ?? 0);
    const duration = Number(ride.estimated_duration_s ?? 0);
    const fare = Number(ride.estimated_fare ?? 0);
    const vehicle = String(category?.name ?? "Ride");
    const body = `${String(ride.pickup_address ?? "Pickup")} → ${String(ride.destination_address ?? "Destination")} · ${distance > 0 ? (distance / 1000).toFixed(1) + " km" : "distance pending"} · ${duration > 0 ? Math.ceil(duration / 60) + " min" : "time pending"} · ${fare > 0 ? "₹" + fare.toFixed(0) : "fare pending"}`;
    await Promise.all(offers.map((offer: { id: string; driver_id: string; expires_at: string }) =>
      notifyUsers(
        url,
        serviceKey,
        [String(offer.driver_id)],
        "driver",
        `New ${vehicle} ride request`,
        body.slice(0, 250),
        {
          type: "ride_offer",
          offer_id: String(offer.id),
          ride_id: rideId,
          expires_at: String(offer.expires_at),
        },
      ),
    ));
  }

  const { data: chainOffers } = await db.from("ride_chain_offers")
    .select("id,driver_id,expires_at")
    .eq("next_ride_id", rideId)
    .eq("status", "offered");
  if (chainOffers?.length) {
    await Promise.all(chainOffers.map((offer: { id: string; driver_id: string; expires_at: string }) =>
      notifyUsers(
        url,
        serviceKey,
        [String(offer.driver_id)],
        "driver",
        "A possible next ride is available",
        "A new request may be available near your current destination. Review it in Quick-Ride.",
        {
          type: "ride_chain_offer",
          chain_offer_id: String(offer.id),
          ride_id: rideId,
          expires_at: String(offer.expires_at),
        },
      ),
    ));
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return error(405, "METHOD_NOT_ALLOWED", "Use POST");

  const authorization = req.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return error(401, "AUTH_REQUIRED", "Sign in before requesting a ride");

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return error(500, "SERVER_CONFIG", "Supabase server configuration is incomplete");

  const authClient = createClient(url, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await authClient.auth.getUser();
  const user = authData.user;
  if (authError || !user) return error(401, "INVALID_SESSION", "Your session is invalid or expired");

  const db = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const [{ data: roleRows, error: roleError }, { data: profile, error: profileError }] = await Promise.all([
    db.from("user_roles").select("role").eq("user_id", user.id).eq("role", "customer"),
    db.from("profiles").select("account_status").eq("id", user.id).maybeSingle(),
  ]);
  if (roleError || profileError) return error(500, "ACCOUNT_LOOKUP", "Unable to verify your account");
  if (!roleRows?.length || profile?.account_status !== "active") {
    return error(403, "CUSTOMER_REQUIRED", "An active customer account is required");
  }

  let body: Json;
  try { body = await req.json(); } catch { return error(400, "INVALID_JSON", "Request body must be valid JSON"); }

  const action = body.action;
  if (action === "dispatch_retry") {
    const rideId = String(body.rideId ?? "");
    if (!/^[0-9a-f-]{36}$/i.test(rideId)) {
      return error(400, "RIDE_REQUIRED", "A valid rideId is required");
    }
    const { data: ride, error: rideError } = await db.from("rides")
      .select("id,status,driver_id,pincode_id,created_at")
      .eq("id", rideId)
      .eq("customer_id", user.id)
      .maybeSingle();
    if (rideError) return error(500, "RIDE_LOOKUP_FAILED", "Unable to verify this ride");
    if (!ride) return error(404, "RIDE_NOT_FOUND", "Ride not found");
    if (ride.driver_id || !["requested", "searching", "offered"].includes(String(ride.status))) {
      return reply(200, { status: ride.status, dispatch: "not_needed" });
    }

    // Keep customer searches bounded to five minutes. The persisted ride row
    // is the source of truth when the app is closed and later reopened.
    const requestedAt = Date.parse(String(ride.created_at ?? ""));
    if (!Number.isFinite(requestedAt) || Date.now() - requestedAt >= 5 * 60 * 1000) {
      const { data: closedRide, error: closeError } = await db.from("rides")
        .update({ status: "no_driver_found" })
        .eq("id", rideId)
        .eq("customer_id", user.id)
        .is("driver_id", null)
        .in("status", ["requested", "searching", "offered"])
        .select("id")
        .maybeSingle();
      if (closeError) return error(500, "DISPATCH_TIMEOUT_FAILED", "The ride search could not be closed safely");
      if (closedRide) {
        await db.from("ride_events").insert({
          ride_id: rideId,
          actor_user_id: user.id,
          event_type: "dispatch_timeout",
          previous_status: ride.status,
          new_status: "no_driver_found",
          details: { search_limit_seconds: 300 },
        });
      }
      return reply(200, { status: closedRide ? "no_driver_found" : ride.status, search_expired: true });
    }

    const { data: pendingOffers, error: pendingError } = await db.from("ride_offers")
      .select("id")
      .eq("ride_id", rideId)
      .eq("status", "pending")
      .gt("expires_at", new Date().toISOString());
    if (pendingError) return error(500, "OFFER_LOOKUP_FAILED", "Unable to check current driver offers");
    if ((pendingOffers ?? []).length > 0) {
      return reply(200, { status: "waiting_for_responses", pending_offers: pendingOffers.length });
    }

    const { data: context, error: contextError } = await db.rpc(
      "get_ride_dispatch_context", { p_ride_id: rideId },
    );
    if (contextError || !context) {
      console.error("Ride dispatch retry context failed", contextError?.message);
      return error(500, "DISPATCH_CONTEXT_FAILED", "Ride dispatch could not be resumed");
    }
    const settings = context.dispatch as Record<string, number>;
    const initial = Number(settings.initial_radius_m ?? 2000);
    const maximum = Number(settings.max_radius_m ?? 15000);
    const step = Number(settings.radius_step_m ?? 2000);
    const { data: lastAttempt, error: attemptError } = await db.from("ride_dispatch_attempts")
      .select("search_radius_m")
      .eq("ride_id", rideId)
      .order("attempted_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    if (attemptError) return error(500, "DISPATCH_HISTORY_FAILED", "Ride dispatch history could not be loaded");
    const radius = lastAttempt
      ? Number(lastAttempt.search_radius_m) + step
      : initial;

    if (!Number.isFinite(radius) || radius > maximum) {
      const { data: closedRide, error: closeError } = await db.from("rides")
        .update({ status: "no_driver_found" })
        .eq("id", rideId)
        .eq("customer_id", user.id)
        .is("driver_id", null)
        .in("status", ["requested", "searching", "offered"])
        .select("id")
        .maybeSingle();
      if (closeError) return error(500, "DISPATCH_TIMEOUT_FAILED", "The ride search could not be closed safely");
      if (closedRide) {
        await db.from("ride_events").insert({
          ride_id: rideId,
          actor_user_id: user.id,
          event_type: "dispatch_timeout",
          previous_status: ride.status,
          new_status: "no_driver_found",
          details: { max_radius_m: maximum },
        });
      }
      return reply(200, { status: closedRide ? "no_driver_found" : ride.status });
    }

    const { data: outcome, error: dispatchError } = await db.rpc("create_ride_offer_batch", {
      p_ride_id: rideId,
      p_radius_m: radius,
    });
    if (dispatchError) {
      console.error("Ride dispatch retry failed", dispatchError.message);
      return error(500, "DISPATCH_RETRY_FAILED", "Nearby drivers could not be contacted. Please retry.");
    }
    if (outcome?.status === "offers_created") {
      await notifyOfferedDrivers(db, url, serviceKey, rideId);
    }
    return reply(200, { status: outcome?.status ?? "unknown", dispatch: outcome });
  }

  if (action === "rebook_details") {
    const rideId = String(body.rideId ?? "");
    if (!rideId) return error(400, "RIDE_REQUIRED", "rideId is required");
    const { data, error: rebookError } = await db.rpc(
      "get_customer_ride_rebook_details",
      { p_customer_id: user.id, p_ride_id: rideId },
    );
    if (rebookError) {
      console.error("Customer Book Again lookup failed", rebookError.message);
      return error(500, "REBOOK_LOOKUP_FAILED", "Previous ride details could not be loaded");
    }
    if (!data) return error(404, "REBOOK_NOT_AVAILABLE", "This ride cannot be booked again");
    return reply(200, { rebook: data, note: "The current fare and driver availability will be recalculated." });
  }

  if (action === "cancel") {
    const rideId = String(body.rideId ?? "");
    const reason = typeof body.reason === "string" ? body.reason.slice(0, 250) : "customer_cancelled";
    if (!rideId) return error(400, "RIDE_REQUIRED", "rideId is required");
    const { data: rideBefore } = await db.from("rides")
      .select("driver_id,shared_auto_trip_id,ride_mode")
      .eq("id", rideId).eq("customer_id", user.id).maybeSingle();
    const { data, error: cancelError } = await db.rpc("customer_cancel_ride", {
      p_customer_id: user.id,
      p_ride_id: rideId,
      p_reason: reason,
    });
    if (cancelError) return error(409, "CANCELLATION_REJECTED", cancelError.message);
    if (rideBefore?.driver_id) await notifyUsers(
      url, serviceKey, [String(rideBefore.driver_id)], "driver",
      rideBefore.shared_auto_trip_id ? "Shared Auto route updated" : "Ride cancelled by customer",
      rideBefore.shared_auto_trip_id
        ? "A passenger cancelled. The shared Auto route has been updated; review the remaining stops."
        : "The customer cancelled this Quick-Ride request.",
      {
        type: rideBefore.shared_auto_trip_id ? "shared_auto_route_updated" : "ride_cancelled",
        ride_id: rideId,
        ...(rideBefore.shared_auto_trip_id ? { shared_auto_trip_id: String(rideBefore.shared_auto_trip_id) } : {}),
      },
    );

    if (rideBefore?.shared_auto_trip_id) {
      const { data: remainingBookings, error: remainingError } = await db.from("shared_auto_trip_bookings")
        .select("customer_id")
        .eq("shared_auto_trip_id", rideBefore.shared_auto_trip_id)
        .eq("status", "confirmed");
      if (remainingError) {
        console.warn("Unable to notify remaining Shared Auto passengers", remainingError.message);
      } else {
        await notifyUsers(
          url,
          serviceKey,
          (remainingBookings ?? []).map((row: { customer_id: string }) => row.customer_id),
          "customer",
          "Shared Auto route updated",
          "A passenger cancelled. Your booking and confirmed fare remain unchanged; the driver route has been updated.",
          { type: "shared_auto_route_updated", shared_auto_trip_id: String(rideBefore.shared_auto_trip_id) },
        );
      }
    }
    if (rideBefore?.shared_auto_trip_id && !rideBefore.driver_id) {
      const { data: trip } = await db.from("shared_auto_trips")
        .select("lead_ride_id,driver_id,status")
        .eq("id", rideBefore.shared_auto_trip_id).maybeSingle();
      if (trip?.status === "matching" && !trip.driver_id && trip.lead_ride_id &&
          String(trip.lead_ride_id) !== rideId) {
        const leadRideId = String(trip.lead_ride_id);
        const { data: dispatchContext, error: dispatchContextError } = await db.rpc(
          "get_ride_dispatch_context", { p_ride_id: leadRideId },
        );
        if (!dispatchContextError && dispatchContext) {
          const settings = dispatchContext.dispatch as Record<string, number>;
          const initial = Number(settings.initial_radius_m ?? 2000);
          const max = Number(settings.max_radius_m ?? 15000);
          const step = Number(settings.radius_step_m ?? 2000);
          let radius = initial;
          while (radius <= max) {
            const { data: outcome, error: dispatchError } = await db.rpc("create_ride_offer_batch", {
              p_ride_id: leadRideId,
              p_radius_m: radius,
            });
            if (dispatchError || outcome?.status !== "no_drivers") break;
            radius += step;
          }
          await notifyOfferedDrivers(db, url, serviceKey, leadRideId);
        }
      }
    }
    return reply(200, { result: data });
  }

  if (action === "revoke_share_links") {
    const rideId = String(body.rideId ?? "");
    if (!rideId) return error(400, "RIDE_REQUIRED", "rideId is required");
    const { data: ride, error: rideError } = await db.from("rides")
      .select("id,customer_id")
      .eq("id", rideId).eq("customer_id", user.id).maybeSingle();
    if (rideError) return error(500, "RIDE_LOOKUP_FAILED", "Unable to verify this ride");
    if (!ride) return error(404, "RIDE_NOT_FOUND", "Ride not found");
    const { data, error: revokeError } = await db.from("ride_share_links")
      .update({ revoked_at: new Date().toISOString() })
      .eq("ride_id", rideId).eq("created_by", user.id)
      .is("revoked_at", null).select("id");
    if (revokeError) return error(500, "SHARE_LINK_REVOKE_FAILED", "Unable to revoke trip-share links");
    return reply(200, { revoked_count: data?.length ?? 0 });
  }

  if (action === "create_share_link") {
    const rideId = String(body.rideId ?? "");
    if (!rideId) return error(400, "RIDE_REQUIRED", "rideId is required");
    const { data: ride, error: rideError } = await db.from("rides")
      .select("id,status,customer_id")
      .eq("id", rideId).eq("customer_id", user.id).maybeSingle();
    if (rideError) return error(500, "RIDE_LOOKUP_FAILED", "Unable to verify this ride");
    if (!ride || !["accepted", "driver_arriving", "arrived", "in_progress"].includes(String(ride.status))) {
      return error(409, "RIDE_NOT_ACTIVE", "A share link can only be created for an active assigned ride");
    }

    const tokenBytes = new Uint8Array(32);
    crypto.getRandomValues(tokenBytes);
    const token = btoa(String.fromCharCode(...tokenBytes))
      .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
    const tokenHash = await sha256Hex(token);
    const now = new Date();
    const expiresAt = new Date(now.getTime() + 12 * 60 * 60 * 1000).toISOString();

    const { data: createdLink, error: insertError } = await db.from("ride_share_links")
      .insert({
        ride_id: rideId,
        created_by: user.id,
        token_hash: tokenHash,
        expires_at: expiresAt,
      })
      .select("id").single();
    if (insertError || !createdLink) {
      return error(500, "SHARE_LINK_CREATE_FAILED", "Unable to create a trip-share link");
    }

    // Create the new link before revoking the old one. If rotation fails,
    // remove the newly issued token so the previous link remains usable.
    const { error: revokeError } = await db.from("ride_share_links")
      .update({ revoked_at: now.toISOString() })
      .eq("ride_id", rideId).eq("created_by", user.id)
      .neq("id", createdLink.id)
      .is("revoked_at", null).gt("expires_at", now.toISOString());
    if (revokeError) {
      await db.from("ride_share_links").delete().eq("id", createdLink.id);
      return error(500, "SHARE_LINK_REVOKE_FAILED", "Unable to rotate the previous trip-share link");
    }

    const baseUrl = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/+$/, "");
    if (!baseUrl) return error(500, "SERVER_CONFIG", "Supabase URL is not configured");
    const shareUrl = baseUrl + "/functions/v1/ride-share?token=" + encodeURIComponent(token);
    const { error: auditError } = await db.from("ride_safety_events").insert({
      ride_id: rideId,
      actor_user_id: user.id,
      event_type: "trip_shared",
      details: {
        source: "customer_app",
        expires_at: expiresAt,
        token_hash_prefix: tokenHash.slice(0, 8),
      },
    });
    if (auditError) console.error("Unable to record trip_shared event", auditError);
    return reply(201, {
      share_url: shareUrl,
      expires_at: expiresAt,
      previous_links_revoked: true,
      note: "Anyone with this link can view the active ride status, route addresses, driver and vehicle details, and fresh driver location until the link expires. Creating another link revokes the previous link.",
    });
  }

  if (action === "safety_event") {
    const rideId = String(body.rideId ?? "");
    if (!rideId) return error(400, "RIDE_REQUIRED", "rideId is required");
    const { data: ride, error: rideError } = await db.from("rides")
      .select("id,status,customer_id")
      .eq("id", rideId).eq("customer_id", user.id).maybeSingle();
    if (rideError) return error(500, "RIDE_LOOKUP_FAILED", "Unable to verify this ride");
    if (!ride || !["accepted", "driver_arriving", "arrived", "in_progress"].includes(String(ride.status))) {
      return error(409, "RIDE_NOT_ACTIVE", "Safety events can only be recorded for an active assigned ride");
    }
    const { data: event, error: eventError } = await db.from("ride_safety_events").insert({
      ride_id: rideId,
      actor_user_id: user.id,
      event_type: "sos_triggered",
      details: {
        source: "customer_app",
        action: "open_india_emergency_dialer",
        recorded_at: new Date().toISOString(),
      },
    }).select("id,event_type,created_at").single();
    if (eventError) return error(500, "SAFETY_EVENT_FAILED", "The SOS event could not be recorded");
    return reply(201, {
      safety_event: event,
      emergency_number: "112",
      note: "The emergency number must still be dialled by the customer. Quick-Ride does not directly dispatch public emergency services.",
    });
  }

  const osrmBaseUrl = (Deno.env.get("OSRM_BASE_URL") ?? "https://router.project-osrm.org").replace(/\/+$/, "");
  const pincode = body.pincode;
  const categoryId = Number(body.vehicleCategoryId);
  const pickup = body.pickup;
  const destination = body.destination;
  const rideMode = body.rideMode === "shared_auto" ? "shared_auto" : "private";
  const passengerCount = Number(body.passengerCount ?? 1);
  if (body.rideMode !== undefined && !["private", "shared_auto"].includes(String(body.rideMode))) {
    return error(400, "INVALID_RIDE_MODE", "Choose a private ride or Shared Auto");
  }
  if (!Number.isSafeInteger(passengerCount) || passengerCount < 1 || passengerCount > 3) {
    return error(400, "INVALID_PASSENGER_COUNT", "Passenger count must be between one and three");
  }
  if (rideMode === "private" && passengerCount !== 1) {
    return error(400, "INVALID_PASSENGER_COUNT", "Passenger count selection is available for Shared Auto only");
  }
  if (!["quote", "book"].includes(String(action))) return error(400, "INVALID_ACTION", "Action must be quote or book");
  if (typeof pincode !== "string" || !/^[1-9][0-9]{5}$/.test(pincode)) return error(400, "INVALID_PINCODE", "Enter a valid six-digit Indian pincode");
  if (!Number.isSafeInteger(categoryId) || categoryId <= 0) return error(400, "INVALID_VEHICLE_CATEGORY", "Choose an available vehicle category");
  if (!validPoint(pickup) || !validPoint(destination)) return error(400, "INVALID_COORDINATES", "Select valid pickup and destination locations within India");

  try {
    const { data: context, error: contextError } = await db.rpc("get_ride_quote_context", {
      p_pincode: pincode,
      p_vehicle_category_id: categoryId,
      p_pickup_longitude: pickup.longitude,
      p_pickup_latitude: pickup.latitude,
    });
    if (contextError || !context) {
      const message = contextError?.message ?? "Service configuration could not be found";
      const code = message.toLowerCase().includes("boundary") ? "PICKUP_BOUNDARY_MISSING" :
        message.toLowerCase().includes("outside") ? "OUTSIDE_SERVICE_AREA" :
        message.toLowerCase().includes("fare") ? "FARE_NOT_CONFIGURED" : "SERVICE_NOT_AVAILABLE";
      return error(409, code, message);
    }

    const coords = `${pickup.longitude},${pickup.latitude};${destination.longitude},${destination.latitude}`;
    let routeUrl: URL;
    try {
      routeUrl = new URL(`${osrmBaseUrl}/route/v1/driving/${coords}`);
    } catch {
      return error(503, "ROUTE_SERVICE_NOT_CONFIGURED", "The OSRM routing service URL is invalid");
    }
    if (!["http:", "https:"].includes(routeUrl.protocol)) {
      return error(503, "ROUTE_SERVICE_NOT_CONFIGURED", "The OSRM routing service must use HTTP or HTTPS");
    }
    routeUrl.searchParams.set("overview", "full");
    routeUrl.searchParams.set("geometries", "geojson");
    routeUrl.searchParams.set("steps", "false");
    routeUrl.searchParams.set("alternatives", "false");

    const routeResponse = await fetch(routeUrl, {
      headers: {
        "User-Agent": "Quick-Ride/0.1 (https://github.com/mauryasujeet698-svg/Quick-Ride)",
        "Accept": "application/json",
      },
      signal: AbortSignal.timeout(12_000),
    });
    if (!routeResponse.ok) return error(502, "ROUTE_PROVIDER_ERROR", "The route service could not calculate this trip");
    const routePayload = await routeResponse.json();
    const route = routePayload?.code === "Ok" ? routePayload?.routes?.[0] : null;
    if (!route || typeof route.distance !== "number" || typeof route.duration !== "number") {
      return error(422, "NO_ROUTE", "No drivable route was found between these locations");
    }

    const fare = context.fare_config as Record<string, number | string>;
    const category = context.vehicle_category as Record<string, unknown>;
    const distanceM = Math.ceil(route.distance);
    const durationS = Math.ceil(route.duration);
    const distanceKm = distanceM / 1000;
    const durationMinutes = durationS / 60;
    const base = Number(fare.base_fare);
    const distanceCharge = distanceKm * Number(fare.per_km_rate);
    const timeCharge = durationMinutes * Number(fare.per_minute_rate);
    const bookingFee = Number(fare.booking_fee);
    const multiplier = Number(fare.multiplier);
    const beforeMinimum = (base + distanceCharge + timeCharge + bookingFee) * multiplier;
    const minimum = Number(fare.minimum_fare);
    const privateEstimatedFare = Math.round(Math.max(minimum, beforeMinimum) * 100) / 100;
    let estimatedFare = privateEstimatedFare;
    let sharedConfig: Record<string, unknown> | null = null;
    if (rideMode === "shared_auto") {
      const normalizedCategory = String(category.code ?? "").toLowerCase().replace(/[^a-z0-9]/g, "");
      if (!["auto", "autorickshaw"].includes(normalizedCategory)) {
        return error(400, "SHARED_AUTO_ONLY", "Shared rides are currently available for Auto only");
      }
      const { data: config, error: configError } = await db.from("shared_auto_configs")
        .select("is_enabled,seat_capacity,max_detour_percent,max_extra_minutes,fare_share_percent_per_seat")
        .eq("pincode_id", Number(context.pincode_id)).maybeSingle();
      if (configError) return error(500, "SHARED_AUTO_CONFIG", "Shared Auto settings could not be loaded");
      if (!config || config.is_enabled !== true) {
        return error(409, "SHARED_AUTO_UNAVAILABLE", "Shared Auto is not enabled in this service pincode");
      }
      if (action === "book" && passengerCount > Number(config.seat_capacity ?? 3)) {
        return error(409, "SHARED_AUTO_CAPACITY", "This Auto cannot accept that many passengers");
      }
      sharedConfig = config as Record<string, unknown>;
      const perSeatPercent = Number(config.fare_share_percent_per_seat ?? 35);
      estimatedFare = Math.round(privateEstimatedFare * perSeatPercent / 100 * passengerCount * 100) / 100;
    }
    const breakdown = {
      provider: "osrm",
      distance_m: distanceM,
      duration_s: durationS,
      base_fare: base,
      distance_charge: Math.round(distanceCharge * 100) / 100,
      time_charge: Math.round(timeCharge * 100) / 100,
      booking_fee: bookingFee,
      multiplier,
      minimum_fare_applied: beforeMinimum < minimum,
      estimated_fare: estimatedFare,
      currency: String(fare.currency ?? "INR"),
      ride_mode: rideMode,
      passenger_count: passengerCount,
      ...(rideMode === "shared_auto" ? {
        private_route_fare: privateEstimatedFare,
        fare_share_percent_per_seat: Number(sharedConfig?.fare_share_percent_per_seat ?? 35),
        shared_seat_fare: Math.round(privateEstimatedFare * Number(sharedConfig?.fare_share_percent_per_seat ?? 35)) / 100,
      } : {}),
    };

    if (action === "quote") {
      let availability: { available_count: number; checked_at: string } | null = null;
      try {
        availability = await getNearbyDriverAvailability(
          db,
          Number(context.pincode_id),
          categoryId,
        );
      } catch (availabilityError) {
        console.warn("Nearby driver availability could not be loaded", String(availabilityError));
      }
      return reply(200, {
        quote: {
          pincode,
          vehicle_category: context.vehicle_category,
          distance_m: distanceM,
          duration_s: durationS,
          estimated_fare: estimatedFare,
          availability,
          currency: breakdown.currency,
          fare_breakdown: breakdown,
          route_geometry: route.geometry,
          commercial_model: (context.commercial_config as Record<string, unknown>).business_model,
          ride_mode: rideMode,
          passenger_count: passengerCount,
          ...(rideMode === "shared_auto" ? {
            shared_auto: {
              max_passengers: Math.min(3, Number(sharedConfig?.seat_capacity ?? 3)),
              fare_per_seat: Math.round(privateEstimatedFare * Number(sharedConfig?.fare_share_percent_per_seat ?? 35)) / 100,
              fare_share_percent_per_seat: Number(sharedConfig?.fare_share_percent_per_seat ?? 35),
            },
          } : {}),
        },
      });
    }

    const idempotencyKey = body.idempotencyKey;
    if (typeof idempotencyKey !== "string" || idempotencyKey.length < 8 || idempotencyKey.length > 128) {
      return error(400, "IDEMPOTENCY_REQUIRED", "A unique idempotency key between 8 and 128 characters is required");
    }

    const otp = secureOtp();
    const otpHash = await sha256Hex(otp);
    const { data: bookingResult, error: bookingError } = await db.rpc("create_ride_booking", {
      p_customer_id: user.id,
      p_pincode: pincode,
      p_vehicle_category_id: categoryId,
      p_pickup_longitude: pickup.longitude,
      p_pickup_latitude: pickup.latitude,
      p_destination_longitude: destination.longitude,
      p_destination_latitude: destination.latitude,
      p_pickup_address: pickup.address,
      p_destination_address: destination.address,
      p_distance_m: distanceM,
      p_duration_s: durationS,
      p_estimated_fare: estimatedFare,
      p_fare_breakdown: breakdown,
      p_booking_idempotency_key: idempotencyKey,
      p_pickup_otp_hash: otpHash,
    });
    if (bookingError || !bookingResult?.ride) {
      const message = bookingError?.message ?? "Booking could not be created";
      return error(409, "BOOKING_REJECTED", message);
    }

    const ride = bookingResult.ride as Record<string, unknown>;
    let sharedAuto: Record<string, unknown> | null = null;
    let sharedAutoJoined = false;
    if (rideMode === "shared_auto" && bookingResult.created === true) {
      const { data: candidates, error: candidateError } = await db.rpc("list_shared_auto_trip_candidates", {
        p_pincode_id: Number(context.pincode_id),
        p_vehicle_category_id: categoryId,
      });
      if (candidateError) {
        await db.rpc("customer_cancel_ride", {
          p_customer_id: user.id, p_ride_id: String(ride.id), p_reason: "shared_auto_matching_failed",
        });
        return error(503, "SHARED_AUTO_MATCHING_UNAVAILABLE", "Shared Auto matching is temporarily unavailable. Please try again.");
      }

      const candidateRows = Array.isArray(candidates) ? candidates as Record<string, unknown>[] : [];
      const maxSeats = Math.min(3, Number(sharedConfig?.seat_capacity ?? 3));
      for (const candidate of candidateRows) {
        const existingBookings = Array.isArray(candidate.bookings)
          ? candidate.bookings as Record<string, unknown>[] : [];
        const usedSeats = existingBookings.reduce(
          (total, item) => total + Number(item.passenger_count ?? 0), 0,
        );
        if (usedSeats + passengerCount > Math.min(maxSeats, Number(candidate.seat_capacity ?? 3))) continue;

        const existingLegs: SharedAutoLeg[] = existingBookings.map((item) => ({
          ride_id: String(item.ride_id),
          passenger_count: Number(item.passenger_count ?? 1),
          pickup_longitude: Number(item.pickup_longitude),
          pickup_latitude: Number(item.pickup_latitude),
          pickup_address: String(item.pickup_address ?? ""),
          destination_longitude: Number(item.destination_longitude),
          destination_latitude: Number(item.destination_latitude),
          destination_address: String(item.destination_address ?? ""),
          estimated_duration_s: Math.max(1, Number(item.estimated_duration_s ?? 1)),
        }));
        const allLegs: SharedAutoLeg[] = [...existingLegs, {
          ride_id: String(ride.id),
          passenger_count: passengerCount,
          pickup_longitude: pickup.longitude,
          pickup_latitude: pickup.latitude,
          pickup_address: pickup.address,
          destination_longitude: destination.longitude,
          destination_latitude: destination.latitude,
          destination_address: destination.address,
          estimated_duration_s: durationS,
        }];
        if (allLegs.some((leg) =>
          !Number.isFinite(leg.pickup_longitude) || !Number.isFinite(leg.pickup_latitude) ||
          !Number.isFinite(leg.destination_longitude) || !Number.isFinite(leg.destination_latitude) ||
          !Number.isFinite(leg.estimated_duration_s)
        )) continue;

        let routePlan: SharedAutoRoute | null = null;
        try {
          routePlan = await calculateSharedAutoRoute(
            allLegs,
            osrmBaseUrl,
            Number(sharedConfig?.max_detour_percent ?? 40),
            Number(sharedConfig?.max_extra_minutes ?? 15),
          );
        } catch (routeError) {
          console.warn("Shared Auto route comparison failed", String(routeError));
          continue;
        }
        if (!routePlan) continue;

        const { data: joinResult, error: joinError } = await db.rpc("join_shared_auto_trip", {
          p_shared_auto_trip_id: String(candidate.id),
          p_ride_id: String(ride.id),
          p_passenger_count: passengerCount,
          p_route_distance_m: routePlan.distance_m,
          p_route_duration_s: routePlan.duration_s,
          p_detour_percent: routePlan.detour_percent,
          p_extra_minutes: routePlan.extra_minutes,
          p_route_plan: routePlan.stops,
        });
        if (joinError || !joinResult) {
          console.warn("Shared Auto candidate lost a reservation race", joinError?.message ?? "empty result");
          continue;
        }
        sharedAutoJoined = true;
        sharedAuto = {
          ...joinResult,
          joined_existing_trip: true,
          detour_percent: routePlan.detour_percent,
          extra_minutes: routePlan.extra_minutes,
          route_distance_m: routePlan.distance_m,
          route_duration_s: routePlan.duration_s,
        };

        const existingCustomerIds = existingBookings
          .map((item) => String(item.customer_id ?? ""))
          .filter((id) => id && id !== user.id);
        await notifyUsers(
          url, serviceKey, existingCustomerIds, "customer",
          "Your Shared Auto booking was updated",
          "Another passenger joined your Auto. Your booking and confirmed fare remain unchanged.",
          { type: "shared_auto_route_updated", shared_auto_trip_id: String(candidate.id) },
        );
        const tripDriverId = joinResult.driver_id ? String(joinResult.driver_id) : null;
        if (tripDriverId) {
          await notifyUsers(
            url, serviceKey, [tripDriverId], "driver",
            "Passenger added to your shared Auto",
            "A compatible passenger booking joined your shared Auto. Review the updated pickup and drop-off list.",
            { type: "shared_auto_booking_added", shared_auto_trip_id: String(candidate.id), ride_id: String(ride.id) },
          );
        }
        break;
      }

      if (!sharedAutoJoined) {
        const { data: createdTrip, error: createTripError } = await db.rpc("create_shared_auto_trip", {
          p_ride_id: String(ride.id),
          p_passenger_count: passengerCount,
          p_route_distance_m: distanceM,
          p_route_duration_s: durationS,
          p_route_plan: null,
        });
        if (createTripError || !createdTrip) {
          await db.rpc("customer_cancel_ride", {
            p_customer_id: user.id, p_ride_id: String(ride.id), p_reason: "shared_auto_setup_failed",
          });
          return error(409, "SHARED_AUTO_BOOKING_FAILED", "The Shared Auto booking could not be prepared. Please try again.");
        }
        sharedAuto = { ...createdTrip, joined_existing_trip: false, reserved_seats: passengerCount };
      }
    }

    let dispatch: Json = sharedAutoJoined
      ? { status: "joined_shared_auto", shared_auto_trip_id: sharedAuto?.shared_auto_trip_id }
      : { status: "not_started" };
    if (bookingResult.created === true && !sharedAutoJoined) {
      const { data: dispatchContext, error: dispatchContextError } = await db.rpc("get_ride_dispatch_context", {
        p_ride_id: ride.id,
      });
      if (!dispatchContextError && dispatchContext) {
        const settings = dispatchContext.dispatch as Record<string, number>;
        const initial = Number(settings.initial_radius_m ?? 2000);
        const max = Number(settings.max_radius_m ?? 15000);
        const step = Number(settings.radius_step_m ?? 2000);
        let radius = initial;
        let outcome: Json = { status: "no_drivers" };
        while (radius <= max) {
          const { data, error: dispatchError } = await db.rpc("create_ride_offer_batch", {
            p_ride_id: ride.id,
            p_radius_m: radius,
          });
          if (dispatchError) {
            outcome = { status: "dispatch_error" };
            break;
          }
          outcome = data as Json;
          if (data?.status === "offers_created" || data?.status === "waiting_for_responses" ||
              data?.status === "ride_assigned" || data?.status === "ride_closed") break;
          radius += step;
        }
        const { data: chained, error: chainError } = await db.rpc("create_ride_chain_offer_batch", {
          p_next_ride_id: ride.id,
        });
        if (!chainError && chained?.status === "offers_created") {
          const { data: chainRows, error: chainRowsError } = await db.from("ride_chain_offers")
            .select("id,driver_id")
            .eq("next_ride_id", String(ride.id))
            .eq("status", "offered")
            .gt("expires_at", new Date().toISOString());
          if (!chainRowsError) {
            for (const chainOffer of chainRows ?? []) {
              await notifyUsers(
                url, serviceKey, [String(chainOffer.driver_id)], "driver",
                "Next ride available near your destination",
                "A customer has booked a ride near your current destination. You can review it without interrupting your active trip.",
                {
                  type: "ride_chain_offer",
                  chain_offer_id: String(chainOffer.id),
                  ride_id: String(ride.id),
                },
              );
            }
          }
        }
        dispatch = {
          ...outcome,
          chain_dispatch: chainError ? { status: "unavailable" } : chained,
        };
      }
    }

    let otpForCustomer: string | undefined;
    if (bookingResult.created === true) {
      const { error: pinSaveError } = await db.from("ride_pickup_pin_secrets").upsert({
        ride_id: ride.id,
        customer_id: user.id,
        pickup_pin: otp,
      }, { onConflict: "ride_id" });
      if (pinSaveError) {
        console.error("Could not persist customer pickup PIN", pinSaveError.message);
        return error(500, "PICKUP_PIN_SAVE_FAILED", "The pickup PIN could not be saved. Please retry opening your ride.");
      }
      await notifyOfferedDrivers(db, url, serviceKey, String(ride.id));
      otpForCustomer = otp;
    } else if (["requested", "searching", "offered"].includes(String(ride.status))) {
      const { error: rotateError } = await db.rpc("rotate_ride_pickup_otp", {
        p_customer_id: user.id,
        p_ride_id: ride.id,
        p_otp_sha256: otpHash,
      });
      if (!rotateError) {
        const { error: pinSaveError } = await db.from("ride_pickup_pin_secrets").upsert({
          ride_id: ride.id,
          customer_id: user.id,
          pickup_pin: otp,
        }, { onConflict: "ride_id" });
        if (pinSaveError) {
          console.error("Could not refresh customer pickup PIN", pinSaveError.message);
        } else {
          otpForCustomer = otp;
        }
      }
    }

    return reply(bookingResult.created === true ? 201 : 200, {
      ride: {
        id: ride.id,
        status: ride.status,
        estimated_fare: estimatedFare,
        currency: breakdown.currency,
        estimated_distance_m: distanceM,
        estimated_duration_s: durationS,
        pickup_address: pickup.address,
        destination_address: destination.address,
      },
      created: bookingResult.created === true,
      pickup_otp: otpForCustomer,
      dispatch,
      ...(sharedAuto ? { shared_auto: sharedAuto } : {}),
    });
  } catch (cause) {
    console.error("ride-booking failed", cause);
    return error(500, "BOOKING_INTERNAL_ERROR", "An unexpected error occurred while processing the ride");
  }
});
