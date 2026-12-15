import { createClient } from "npm:@supabase/supabase-js@2.57.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-mapbox-public",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
type Json = Record<string, unknown>;
function respond(status: number, body: Json) {
  return new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });
}
function fail(status: number, code: string, message: string) {
  return respond(status, { error: { code, message } });
}
function isPincode(value: unknown): value is string {
  return typeof value === "string" && /^[1-9][0-9]{5}$/.test(value);
}
async function sha256(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((v) => v.toString(16).padStart(2, "0")).join("");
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
      body: JSON.stringify({ userIds: recipients, appRole, title, body: message, data }),
      signal: AbortSignal.timeout(10000),
    });
    if (!result.ok) console.warn("Push notification was not delivered", result.status);
  } catch (cause) {
    console.warn("Push notification request failed", String(cause));
  }
}

async function notifyOfferedDrivers(db: any, url: string, serviceKey: string, rideId: string) {
  const { data: offers } = await db.rpc("claim_offer_pushes", { p_ride_id: rideId, p_chain: false });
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

  const { data: chainOffers } = await db.rpc("claim_offer_pushes", { p_ride_id: rideId, p_chain: true });
  if (chainOffers?.length) {
    await Promise.all(chainOffers.map((offer: { id: string; driver_id: string; expires_at: string }) =>
      notifyUsers(
        url,
        serviceKey,
        [String(offer.driver_id)],
        "driver",
        "A possible next ride is available",
        "A new request may be available near your current destination. Review it in Alvzyo Ride.",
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
  if (req.method !== "POST") return fail(405, "METHOD_NOT_ALLOWED", "Use POST");

  const authorization = req.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return fail(401, "AUTH_REQUIRED", "Sign in first");
  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return fail(500, "SERVER_CONFIG", "Server configuration is incomplete");

  const auth = createClient(url, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await auth.auth.getUser();
  const user = authData.user;
  if (authError || !user) return fail(401, "INVALID_SESSION", "Your session is invalid or expired");

  const db = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const [{ data: roles, error: roleError }, { data: profile, error: profileError }, { data: driver, error: driverError }] =
    await Promise.all([
      db.from("user_roles").select("role").eq("user_id", user.id),
      db.from("profiles").select("account_status").eq("id", user.id).maybeSingle(),
      db.from("driver_profiles").select("user_id,verification_status,availability_status,active_pincode_id").eq("user_id", user.id).maybeSingle(),
    ]);
  if (roleError || profileError || driverError) return fail(500, "ACCOUNT_LOOKUP", "Unable to verify your account");
  if (profile?.account_status !== "active") return fail(403, "ACCOUNT_INACTIVE", "Your account is not active");

  let body: Json;
  try { body = await req.json(); } catch { return fail(400, "INVALID_JSON", "Request body must be valid JSON"); }
  const action = body.action;

  if (action === "onboarding_state") {
    return respond(200,{registered:driver!==null});
  }
  if (action === "get_my_driver_details") {
    const {data:details,error}=await db.from("driver_profiles").select("verification_status,vehicle_make,vehicle_model,vehicle_registration,vehicle_color,vehicle_categories(name)").eq("user_id",user.id).maybeSingle();
    if (error) return fail(500,"DRIVER_DETAILS_FAILED","Driver details are temporarily unavailable");
    const category = details?.vehicle_categories as unknown as { name?: string } | null;
    return respond(200, { driver: details ? { ...details, vehicle_category_name: category?.name } : null });
  }
  if(action==="view_my_document"){
    const {data:doc,error}=await db.from("driver_documents").select("object_path,storage_bucket")
      .eq("driver_id",user.id).eq("id",String(body.documentId)).maybeSingle();
    if(error || !doc || !doc.object_path.startsWith(user.id+"/") || doc.storage_bucket!=="driver-documents") return fail(404,"NOT_FOUND","Document unavailable");
    const {data:link,error:signError}=await db.storage.from("driver-documents").createSignedUrl(doc.object_path,60);
    if(signError || !link) return fail(503,"DOCUMENT_ERROR","Unable to open document");
    return respond(200,{url:link.signedUrl});
  }

  if (action === "safety_event") {
    if (!driver || driver.verification_status !== "approved") {
      return fail(403, "APPROVED_DRIVER_REQUIRED", "An approved driver account is required");
    }
    const rideId = String(body.rideId ?? "");
    if (!rideId) return fail(400, "RIDE_REQUIRED", "rideId is required");
    const { data: ride, error: rideError } = await db.from("rides")
      .select("id,status,driver_id")
      .eq("id", rideId).eq("driver_id", user.id).maybeSingle();
    if (rideError) return fail(500, "RIDE_LOOKUP_FAILED", "Unable to verify this assigned ride");
    if (!ride || !["accepted", "driver_arriving", "arrived", "in_progress"].includes(String(ride.status))) {
      return fail(409, "RIDE_NOT_ACTIVE", "Safety events can only be recorded for an active assigned ride");
    }
    const { data: event, error: eventError } = await db.from("ride_safety_events").insert({
      ride_id: rideId,
      actor_user_id: user.id,
      event_type: "sos_triggered",
      details: {
        source: "driver_app",
        action: "open_india_emergency_dialer",
        recorded_at: new Date().toISOString(),
      },
    }).select("id,event_type,created_at").single();
    if (eventError) return fail(500, "SAFETY_EVENT_FAILED", "The SOS event could not be recorded");
    const { data: adminRoles } = await db.from("user_roles")
      .select("user_id").in("role", ["admin", "operations"]);
    await notifyUsers(
      url, serviceKey,
      (adminRoles ?? []).map((row: { user_id: string }) => row.user_id),
      "admin",
      "Alvzyo Ride safety alert",
      "A ride SOS event has been recorded. Review the safety queue.",
      { type: "safety_alert", ride_id: rideId, safety_event_id: String(event.id) },
    );
    return respond(201, {
      safety_event: event,
      emergency_number: "112",
      note: "The emergency number must still be dialled by the driver. Alvzyo Ride does not directly dispatch public emergency services.",
    });
  }

  if (action === "get_earnings") {
    if (!driver || driver.verification_status !== "approved") {
      return fail(403, "APPROVED_DRIVER_REQUIRED", "Earnings are available after driver approval");
    }
    const [
      { data: commissions, error: commissionError },
      { data: completedRides, error: ridesError, count: completedRideCount },
      { data: subscriptions, error: subscriptionError },
      { data: payments, error: paymentError },
      { data: ledger, error: ledgerError },
    ] = await Promise.all([
      db.from("ride_commissions")
        .select("ride_id,fare_amount,commission_amount,currency,settlement_status,created_at")
        .eq("driver_id", user.id).order("created_at", { ascending: false }).limit(50),
      db.from("rides")
        .select("id,completed_at,final_fare,estimated_fare,actual_distance_m,actual_duration_s,currency", { count: "exact" })
        .eq("driver_id", user.id).eq("status", "completed")
        .order("completed_at", { ascending: false }).limit(30),
      db.from("driver_subscriptions")
        .select("id,status,period_start,period_end,amount,currency,pincode_id,created_at")
        .eq("driver_id", user.id).order("created_at", { ascending: false }).limit(12),
      db.from("payment_records")
        .select("id,payment_purpose,payment_method,status,amount,currency,captured_at,created_at")
        .or(`payer_user_id.eq.${user.id},payee_user_id.eq.${user.id}`)
        .order("created_at", { ascending: false }).limit(20),
      db.from("ledger_entries")
        .select("id,entry_type,direction,amount,currency,status,description,created_at")
        .eq("owner_user_id", user.id).order("created_at", { ascending: false }).limit(30),
    ]);
    if (commissionError || ridesError || subscriptionError || paymentError || ledgerError) {
      return fail(500, "EARNINGS_LOOKUP_FAILED", "Unable to load driver earnings and settlement records");
    }

    // Summarize the same recent completed-ride window for every commercial
    // model. Subscription-only rides have no ride_commissions row, so gross
    // fare must come from completed rides and commission defaults to zero.
    const commissionByRide = new Map((commissions ?? []).map((row) => [
      String(row.ride_id),
      {
        amount: Number(row.commission_amount ?? 0),
        currency: String(row.currency ?? "INR"),
      },
    ]));
    const totals: Record<string, {
      completed_rides: number;
      gross_fare: number;
      platform_commission: number;
      after_commission: number;
    }> = {};
    for (const ride of completedRides ?? []) {
      const currency = String(ride.currency ?? "INR");
      const commission = commissionByRide.get(String(ride.id));
      const gross = Number(ride.final_fare ?? 0);
      const fee = commission?.currency === currency ? commission.amount : 0;
      const value = totals[currency] ?? {
        completed_rides: 0,
        gross_fare: 0,
        platform_commission: 0,
        after_commission: 0,
      };
      value.completed_rides += 1;
      value.gross_fare += gross;
      value.platform_commission += fee;
      value.after_commission += gross - fee;
      totals[currency] = value;
    }

    return respond(200, {
      totals,
      summary_window: "latest_30_completed_rides",
      recent_window_ride_count: (completedRides ?? []).length,
      completed_ride_count: completedRideCount ?? (completedRides ?? []).length,
      recent_completed_rides: completedRides ?? [],
      commissions: commissions ?? [],
      subscriptions: subscriptions ?? [],
      payments: payments ?? [],
      ledger: ledger ?? [],
      settlement_note: "Fare and commission totals summarize the latest 30 completed rides. They are accounting records, not confirmation of a bank payout.",
    });
  }

  if (action === "apply_driver") {
    const categoryId = Number(body.vehicleCategoryId);
    const registration = typeof body.vehicleRegistration === "string" ? body.vehicleRegistration.trim().toUpperCase() : "";
    const make = typeof body.vehicleMake === "string" ? body.vehicleMake.trim() : "";
    const model = typeof body.vehicleModel === "string" ? body.vehicleModel.trim() : "";
    const color = typeof body.vehicleColor === "string" ? body.vehicleColor.trim() : "";
    if (!Number.isSafeInteger(categoryId) || !registration || !make || !model) {
      return fail(400, "APPLICATION_FIELDS_REQUIRED", "Vehicle category, registration, make and model are required");
    }
    const { data: category } = await db.from("vehicle_categories").select("id").eq("id", categoryId).eq("is_active", true).maybeSingle();
    if (!category) return fail(400, "INVALID_VEHICLE_CATEGORY", "Choose an active vehicle category");
    if (driver?.verification_status === "approved") return fail(409, "ALREADY_APPROVED", "This account already has an approved driver profile");
    if (driver && driver.verification_status!=="rejected") return fail(409,"EXISTING_APPLICATION","Application already submitted");
    const application = {
      user_id: user.id,
      vehicle_category_id: categoryId,
      vehicle_registration: registration,
      vehicle_make: make,
      vehicle_model: model,
      vehicle_color: color || null,
      verification_status: "pending",
      availability_status: "offline",
    };
    const change=driver ? db.from("driver_profiles").update(application).eq("user_id",user.id).eq("verification_status","rejected")
      : db.from("driver_profiles").insert(application);
    const {data,error}=await change.select("user_id,verification_status,vehicle_category_id,vehicle_registration,vehicle_make,vehicle_model,vehicle_color").single();
    if (error) return fail(400, "APPLICATION_FAILED", error.message);
    return respond(201, { driver_application: data, next_step: "upload_documents" });
  }

  if (action === "list_documents") {
    if (!driver) return respond(200, { documents: [] });
    const { data, error } = await db.from("driver_documents")
      .select("id,document_type,verification_status,document_number_last4,issued_at,expires_at,review_note,reviewed_at,created_at")
      .eq("driver_id", user.id)
      .order("created_at", { ascending: false });
    if (error) return fail(500, "DOCUMENT_LIST_FAILED", "Unable to load your uploaded documents");
    return respond(200, { documents: data ?? [] });
  }

  if (action === "register_document") {
    if (!driver || !["pending", "under_review"].includes(String(driver.verification_status))) {
      return fail(409, "DRIVER_PROFILE_REQUIRED", "A pending driver application is required to upload documents");
    }
    const documentType = String(body.documentType ?? "");
    const allowedTypes = new Set([
      "driving_license", "vehicle_rc", "insurance", "permit",
      "identity", "address_proof", "profile_photo", "other",
    ]);
    const objectPath = typeof body.objectPath === "string" ? body.objectPath : "";
    const contentType = String(body.contentType ?? "");
    const byteSize = Number(body.byteSize);
    const last4 = typeof body.documentNumberLast4 === "string" ? body.documentNumberLast4.trim() : "";
    const issuedAt = typeof body.issuedAt === "string" ? body.issuedAt.slice(0, 10) : null;
    const expiresAt = typeof body.expiresAt === "string" ? body.expiresAt.slice(0, 10) : null;
    const pathParts = objectPath.split("/");
    if (!allowedTypes.has(documentType)) return fail(400, "INVALID_DOCUMENT_TYPE", "Choose a supported driver document type");
    if (pathParts.length !== 3 || pathParts[0] !== user.id || pathParts[1] !== documentType ||
        !/^[A-Za-z0-9._-]{1,140}$/.test(pathParts[2])) {
      return fail(400, "INVALID_OBJECT_PATH", "The uploaded document path is invalid");
    }
    if (!["application/pdf", "image/jpeg", "image/png"].includes(contentType) ||
        !Number.isInteger(byteSize) || byteSize < 1 || byteSize > 5 * 1024 * 1024) {
      return fail(400, "INVALID_DOCUMENT_FILE", "Documents must be PDF, JPG or PNG and no larger than 5 MB");
    }
    if (last4 && !/^\d{4}$/.test(last4)) return fail(400, "INVALID_DOCUMENT_NUMBER", "Only the final four document-number digits may be saved");
    if ((issuedAt && !/^\d{4}-\d{2}-\d{2}$/.test(issuedAt)) ||
        (expiresAt && !/^\d{4}-\d{2}-\d{2}$/.test(expiresAt))) {
      return fail(400, "INVALID_DOCUMENT_DATE", "Document dates must use YYYY-MM-DD");
    }
    const { data: signedFile, error: fileError } = await db.storage
      .from("driver-documents")
      .createSignedUrl(objectPath, 60);
    if (fileError || !signedFile?.signedUrl) {
      return fail(400, "DOCUMENT_OBJECT_NOT_FOUND", "The uploaded file could not be verified in private storage");
    }
    const { data, error } = await db.from("driver_documents").insert({
      driver_id: user.id,
      document_type: documentType,
      storage_bucket: "driver-documents",
      object_path: objectPath,
      document_number_last4: last4 || null,
      issued_at: issuedAt,
      expires_at: expiresAt,
      verification_status: "pending",
    }).select("id,document_type,verification_status,created_at").single();
    if (error) return fail(400, "DOCUMENT_REGISTER_FAILED", error.message);
    return respond(201, { document: data });
  }

  if (action === "request_service_pincode") {
    if (!driver) return fail(409, "DRIVER_PROFILE_REQUIRED", "Submit a driver application first");
    const pincode = body.pincode;
    if (!isPincode(pincode)) return fail(400, "INVALID_PINCODE", "Enter a valid six-digit Indian pincode");
    const { data, error } = await db.rpc("request_driver_service_pincode", {
      p_driver_id: user.id,
      p_pincode: pincode,
      p_is_primary: body.isPrimary === true,
    });
    if (error) return fail(400, "PINCODE_REQUEST_FAILED", error.message);
    return respond(201, { service_pincode_request: data });
  }

  const isDriver = roles?.some((row: { role: string }) => row.role === "driver") === true;
  if (!isDriver || !driver) return fail(403, "DRIVER_ROLE_REQUIRED", "Driver access has not been approved");
  if (driver.verification_status !== "approved" && !["update_location"].includes(String(action))) {
    return fail(403, "DRIVER_NOT_APPROVED", "Your driver documents and profile must be approved first");
  }

  try {
    if (action === "get_offer_details") {
      const offerId = String(body.offerId ?? "");
      if (!offerId) return fail(400, "OFFER_REQUIRED", "offerId is required");
      const { data: offer, error: offerError } = await db.from("ride_offers")
        .select("id,ride_id,status,expires_at")
        .eq("id", offerId)
        .eq("driver_id", user.id)
        .maybeSingle();
      if (offerError) return fail(500, "OFFER_LOOKUP_FAILED", "Unable to load this ride offer");
      if (!offer) return fail(404, "OFFER_NOT_FOUND", "This ride offer was not found for your account");
      if (String(offer.status) !== "pending" ||
          !Number.isFinite(Date.parse(String(offer.expires_at))) ||
          Date.parse(String(offer.expires_at)) <= Date.now()) {
        return fail(409, "OFFER_EXPIRED", "This ride offer has expired or is no longer available");
      }
      const { data: ride, error: rideError } = await db.from("rides")
        .select("id,parcel_description,pickup_address,destination_address,estimated_fare,estimated_distance_m,estimated_duration_s,vehicle_category_id,currency")
        .eq("id", offer.ride_id)
        .maybeSingle();
      if (rideError || !ride) return fail(404, "RIDE_NOT_FOUND", "Ride details are no longer available");
      const { data: approach } = await db.rpc("offer_pickup",{p_offer:offerId,p_driver:user.id});
      const { data: category } = await db.from("vehicle_categories")
        .select("name,code")
        .eq("id", ride.vehicle_category_id)
        .maybeSingle();
      return respond(200, {
        offer,
        offline: driver?.availability_status === "offline",
        ride: {
          ...ride, approach,
          vehicle_category_name: category?.name ?? "Ride",
          vehicle_category_code: category?.code ?? null,
        },
      });
    }

    if (action === "set_online") {
      const longitude = body.longitude;
      const latitude = body.latitude;
      const accuracy = body.accuracyM;
      if (typeof longitude !== "number" || !Number.isFinite(longitude) ||
          typeof latitude !== "number" || !Number.isFinite(latitude)) {
        return fail(400, "LOCATION_REQUIRED", "A current GPS location is required to go online");
      }
      if (typeof accuracy !== "number" || !Number.isFinite(accuracy)) {
        return fail(400, "LOCATION_ACCURACY_REQUIRED", "GPS accuracy could not be verified. Try again in an open area");
      }
      const start=(p_postcode:string|null)=>db.rpc("start_driver_session",{
        p_driver_id:user.id,p_longitude:longitude,p_latitude:latitude,p_accuracy_m:accuracy,p_postcode,
      });
      let {data,error}=await start(null);
      if(!error && data?.serviceable===false){
        // No polygon matched. Only trust a provider lookup, never a typed pincode.
        const key=Deno.env.get("MAPBOX_ACCESS_TOKEN") || req.headers.get("x-mapbox-public") || "";
        let pin:string|undefined;
        if(/^pk\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+$/.test(key) && key.length<512){
          try {
            const geocode=new URL("https://api.mapbox.com/search/geocode/v6/reverse");
            geocode.search=new URLSearchParams({longitude:String(longitude),latitude:String(latitude),
              country:"in",types:"postcode",access_token:key}).toString();
            const result=await fetch(geocode,{signal:AbortSignal.timeout(5000)});
            if(result.ok)pin=(await result.json())?.features?.[0]?.properties?.name;
          }catch{ /* Legacy deployments can still use the existing geocoder. */ }
        }
        if(!isPincode(pin)){
          try{
            const geo=await fetch("https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat="+latitude+"&lon="+longitude,
              {headers:{"User-Agent":"AlvzyoRide/1.0"},signal:AbortSignal.timeout(6000)});
            if(geo.ok) pin=(await geo.json())?.address?.postcode;
          }catch{ return fail(503,"LOCATION_LOOKUP","Could not verify the current area. Please retry."); }
        }
        if(isPincode(pin))({data,error}=await start(pin));
      }
      if (error) return fail(409, "AVAILABILITY_UPDATE_FAILED", error.message);
      return respond(200, { availability: data });
    }

    if (action === "set_offline") {
      const { data, error } = await db.rpc("set_driver_availability", {
        p_driver_id: user.id,
        p_pincode: null,
        p_online: false,
      });
      if (error) return fail(409, "AVAILABILITY_UPDATE_FAILED", error.message);
      return respond(200, { availability: data });
    }

    if (action === "record_offline_dispatch_location") {
      const { error } = await db.rpc("record_offline_dispatch_location", {
        p_driver_id: user.id,
        p_latitude: body.latitude,
        p_longitude: body.longitude,
        p_accuracy_m: body.accuracyM,
        p_recorded_at: body.recordedAt,
      });
      if (error) return fail(400, "LOCATION_REJECTED", "A fresh and accurate GPS fix is required");
      return respond(200, { recorded: true });
    }

    if (action === "update_location") {
      const longitude = body.longitude;
      const latitude = body.latitude;
      const accuracy = body.accuracyM ?? null;
      const speed = body.speedMps ?? null;
      const heading = body.headingDegrees ?? null;
      const recordedAt = typeof body.recordedAt === "string" ? body.recordedAt : new Date().toISOString();
      if (typeof longitude !== "number" || !Number.isFinite(longitude) ||
          typeof latitude !== "number" || !Number.isFinite(latitude)) {
        return fail(400, "INVALID_LOCATION", "Valid longitude and latitude are required");
      }
      const { data, error } = await db.rpc("record_driver_ride_location", {
        p_driver_id: user.id,
        p_longitude: longitude,
        p_latitude: latitude,
        p_accuracy_m: accuracy,
        p_speed_mps: typeof speed==="number" && speed>=0 ? speed:null,
        p_heading_degrees: typeof heading==="number" && heading>=0 && heading<360 ? heading:null,
        p_recorded_at: recordedAt,
      });
      if (error) return fail(400, "LOCATION_REJECTED", error.message);
      return respond(200, { location: data });
    }

    if (action === "accept_offer") {
      const offerId = String(body.offerId ?? "");
      if (!offerId) return fail(400, "OFFER_REQUIRED", "offerId is required");
      const { data: offer } = await db.from("ride_offers")
        .select("ride_id").eq("id", offerId).eq("driver_id", user.id).maybeSingle();
      const { data, error } = await db.rpc("accept_ride_offer", { p_offer_id: offerId, p_driver_id: user.id });
      if (error) return fail(409, "OFFER_NOT_ACCEPTED", error.message);
      if (offer?.ride_id) {
        const { data: ride } = await db.from("rides")
          .select("customer_id,shared_auto_trip_id")
          .eq("id", offer.ride_id).maybeSingle();
        let customerIds = ride?.customer_id ? [String(ride.customer_id)] : [];
        if (ride?.shared_auto_trip_id) {
          const { data: bookings } = await db.from("shared_auto_trip_bookings")
            .select("customer_id").eq("shared_auto_trip_id", ride.shared_auto_trip_id).eq("status", "confirmed");
          customerIds = (bookings ?? []).map((row: { customer_id: string }) => row.customer_id);
        }
        await notifyUsers(
          url, serviceKey, customerIds, "customer",
          ride?.shared_auto_trip_id ? "Your Shared Auto driver is assigned" : "Your driver is assigned",
          ride?.shared_auto_trip_id
            ? "Your shared Auto has been assigned. Follow your own pickup and drop-off details in Alvzyo Ride."
            : "A driver accepted your Alvzyo Ride request.",
          {
            type: ride?.shared_auto_trip_id ? "shared_auto_driver_assigned" : "driver_assigned",
            ride_id: String(offer.ride_id),
            ...(ride?.shared_auto_trip_id ? { shared_auto_trip_id: String(ride.shared_auto_trip_id) } : {}),
          },
        );
      }
      return respond(200, { result: data });
    }

    if (action === "reject_offer") {
      const offerId = String(body.offerId ?? "");
      if (!offerId) return fail(400, "OFFER_REQUIRED", "offerId is required");
      const { data: offer } = await db.from("ride_offers").select("ride_id").eq("id", offerId).eq("driver_id", user.id).maybeSingle();
      if (!offer) return fail(404, "OFFER_NOT_FOUND", "Ride offer was not found");
      const { data, error } = await db.rpc("reject_ride_offer", { p_offer_id: offerId, p_driver_id: user.id });
      if (error) return fail(409, "OFFER_NOT_REJECTED", error.message);
      const dispatch = await dispatchNext(db, String(offer.ride_id));
      await notifyOfferedDrivers(db, url, serviceKey, String(offer.ride_id));
      return respond(200, { result: data, dispatch });
    }

    if (action === "get_shared_auto_trip") {
      const rideId = String(body.rideId ?? "");
      if (!rideId) return fail(400, "RIDE_REQUIRED", "rideId is required");
      const { data: ride, error: rideError } = await db.from("rides")
        .select("id,shared_auto_trip_id,driver_id")
        .eq("id", rideId).eq("driver_id", user.id).maybeSingle();
      if (rideError) return fail(500, "SHARED_AUTO_LOOKUP_FAILED", "Unable to verify this assigned trip");
      if (!ride?.shared_auto_trip_id) return fail(404, "SHARED_AUTO_NOT_FOUND", "This ride is not part of a shared Auto trip");
      const { data, error } = await db.rpc("get_shared_auto_trip_for_ride", { p_ride_id: rideId });
      if (error) return fail(500, "SHARED_AUTO_LOOKUP_FAILED", "Unable to load the shared Auto route");
      return respond(200, { shared_auto_trip: data });
    }

    if (action === "set_shared_stop_status") {
      const tripId = String(body.sharedAutoTripId ?? "");
      const stopId = Number(body.stopId);
      const nextStatus = String(body.status ?? "");
      if (!tripId || !Number.isSafeInteger(stopId) || !["arrived", "completed"].includes(nextStatus)) {
        return fail(400, "SHARED_AUTO_STOP_FIELDS", "A shared Auto trip, stop and valid status are required");
      }
      const { data, error } = await db.rpc("set_shared_auto_stop_status", {
        p_shared_auto_trip_id: tripId,
        p_stop_id: stopId,
        p_driver_id: user.id,
        p_next_status: nextStatus,
      });
      if (error) return fail(409, "SHARED_AUTO_STOP_REJECTED", error.message);
      return respond(200, { stop: data });
    }

    if (action === "preaccept_chain") {
      const chainOfferId = String(body.chainOfferId ?? "");
      if (!chainOfferId) return fail(400, "CHAIN_OFFER_REQUIRED", "chainOfferId is required");
      const { data, error } = await db.rpc("preaccept_ride_chain_offer", {
        p_chain_offer_id: chainOfferId,
        p_driver_id: user.id,
      });
      if (error) return fail(409, "CHAIN_OFFER_NOT_ACCEPTED", error.message);
      return respond(200, { result: data });
    }

    if (action === "reject_chain") {
      const chainOfferId = String(body.chainOfferId ?? "");
      if (!chainOfferId) return fail(400, "CHAIN_OFFER_REQUIRED", "chainOfferId is required");
      const { data: offer } = await db.from("ride_chain_offers").select("next_ride_id").eq("id", chainOfferId).eq("driver_id", user.id).maybeSingle();
      if (!offer) return fail(404, "CHAIN_OFFER_NOT_FOUND", "Ride-chain offer was not found");
      const { data, error } = await db.from("ride_chain_offers").update({
        status: "rejected", responded_at: new Date().toISOString(),
      }).eq("id", chainOfferId).eq("driver_id", user.id).eq("status", "offered").select("id").maybeSingle();
      if (error || !data) return fail(409, "CHAIN_OFFER_NOT_REJECTED", error?.message ?? "Offer is no longer available");
      const { data: next, error: nextError } = await db.rpc("create_ride_chain_offer_batch", { p_next_ride_id: offer.next_ride_id });
      await notifyOfferedDrivers(db, url, serviceKey, String(offer.next_ride_id));
      return respond(200, { status: "rejected", next_chain_dispatch: nextError ? { status: "unavailable" } : next });
    }

    if (["arriving", "arrived", "start", "cancel"].includes(String(action))) {
      const rideId = String(body.rideId ?? "");
      if (!rideId) return fail(400, "RIDE_REQUIRED", "rideId is required");
      let otpHash: string | null = null;
      if (action === "start") {
        const otp = typeof body.pickupOtp === "string" ? body.pickupOtp.trim() : "";
        if (!/^\d{4}$/.test(otp)) return fail(400, "INVALID_OTP", "Enter the four-digit pickup PIN");
        otpHash = await sha256(otp);
      }
      const { data: rideBefore } = await db.from("rides").select("customer_id")
        .eq("id", rideId).eq("driver_id", user.id).maybeSingle();
      const { data, error } = action==="cancel" ? await db.rpc("cancel_driver_with_reason",{
        p_ride:rideId,p_driver:user.id,p_reason:body.reason??"Driver cancelled"
      }) : await db.rpc("driver_ride_transition", {
        p_ride_id: rideId,
        p_driver_id: user.id,
        p_action: action,
        p_otp_sha256: otpHash,
      });
      if (error) return fail(409, "RIDE_TRANSITION_FAILED", error.message);
      if (data?.ok !== true) {
        const code = String(data?.code ?? "RIDE_TRANSITION_REJECTED");
        if (action === "start" && code === "OTP_INVALID") {
          return fail(409, "OTP_INVALID", "Wrong pickup PIN. Please check the PIN with the customer and try again.");
        }
        if (action === "start" && code === "OTP_RATE_LIMIT") {
          return fail(429, "OTP_RATE_LIMIT", "Too many incorrect PIN attempts. Please contact support.");
        }
        return fail(409, code, "The ride cannot move to this status");
      }
      if (rideBefore?.customer_id) {
        const eventMessages: Record<string, { title: string; body: string }> = {
          arriving: { title: "Your driver is on the way", body: "Your Alvzyo Ride driver is heading to the pickup point." },
          arrived: { title: "Your driver has arrived", body: "Your driver is waiting at the pickup point." },
          start: { title: "Your ride has started", body: "Your Alvzyo Ride trip is now in progress." },
          cancel: { title: "Driver cancelled the ride", body: "Your driver cancelled this trip. Open Alvzyo Ride for the latest status." },
        };
        const notice = eventMessages[String(action)];
        if (notice) await notifyUsers(
          url, serviceKey, [String(rideBefore.customer_id)], "customer",
          notice.title, notice.body,
          { type: `ride_${String(action)}`, ride_id: rideId },
        );
      }
      return respond(200, { result: data });
    }

    if (action === "complete") {
      const rideId = String(body.rideId ?? "");
      if (!rideId) return fail(400, "RIDE_REQUIRED", "rideId is required");
      const { data: rideBefore } = await db.from("rides")
        .select("customer_id,shared_auto_trip_id,parcel_description")
        .eq("id", rideId).eq("driver_id", user.id).maybeSingle();
      if (!rideBefore) return fail(404, "RIDE_NOT_FOUND", "This ride is not assigned to you");
      const early = !rideBefore.parcel_description && typeof body.earlyReason === "string";
      const { data, error } = await db.rpc(rideBefore.parcel_description ? "finish_delivery" : early ? "confirm_short_trip" : "finish_ride_from_track", {
        ...(early ? {p_reason:body.earlyReason} : {}),
        ...(rideBefore.parcel_description ? {p_code: String(body.deliveryCode ?? "")} : {}),
        p_ride_id: rideId,
        p_driver_id: user.id,
      });
      if (data?.error) return fail(409,"DELIVERY_PIN",data.error === "locked" ? "Retry in ten minutes" : "Check the six-digit delivery code");
      if (error) return fail(409, "RIDE_COMPLETION_FAILED", error.message);
      if (data?.duplicate) return respond(200,{result:data});
      if (rideBefore.customer_id) await notifyUsers(
        url, serviceKey, [String(rideBefore.customer_id)], "customer",
        "Your ride is complete",
        "Your Alvzyo Ride trip has been marked complete.",
        { type: "ride_completed", ride_id: rideId },
      );
      const { count: activeRideCount, error: activeError } = await db.from("rides")
        .select("id", { count: "exact", head: true })
        .eq("driver_id", user.id)
        .in("status", ["accepted", "driver_arriving", "arrived", "in_progress"]);
      if (!activeError && (activeRideCount ?? 0) > 0) {
        await db.from("driver_profiles").update({ availability_status: "busy" }).eq("user_id", user.id);
      }
      return respond(200, { result: data });
    }

    return fail(400, "UNSUPPORTED_ACTION", "Unsupported driver action");
  } catch (cause) {
    console.error("driver-ride-actions failed", cause);
    return fail(500, "DRIVER_ACTION_ERROR", "Unexpected error while processing the driver action");
  }
});

// The service-role client calls dynamically selected SQL RPCs and tables that are
// intentionally not generated into a static Supabase Database type in this Edge Function.
async function dispatchNext(db: any, rideId: string): Promise<Json> {
  const { data: context, error: contextError } = await db.rpc("get_ride_dispatch_context", { p_ride_id: rideId });
  if (contextError || !context) return { status: "unavailable" };
  const settings = context.dispatch as Record<string, number>;
  const initial = Number(settings.initial_radius_m ?? 2000);
  const max = Number(settings.max_radius_m ?? 15000);
  const step = Number(settings.radius_step_m ?? 2000);
  const { data: last } = await db.from("ride_dispatch_attempts").select("search_radius_m")
    .eq("ride_id", rideId).order("attempted_at", { ascending: false }).limit(1).maybeSingle();
  let radius = last ? Math.min(max, Number(last.search_radius_m) + step) : initial;
  let outcome: Json = { status: "no_drivers" };
  while (radius <= max) {
    const { data, error } = await db.rpc("create_ride_offer_batch", { p_ride_id: rideId, p_radius_m: radius });
    if (error) { outcome = { status: "dispatch_error" }; break; }
    outcome = data as Json;
    if (data?.status !== "no_drivers") break;
    if (radius >= max) break;
    radius = Math.min(max, radius + step);
  }
  const { data: chain, error: chainError } = await db.rpc("create_ride_chain_offer_batch", { p_next_ride_id: rideId });
  return { ...outcome, chain_dispatch: chainError ? { status: "unavailable" } : chain };
}
