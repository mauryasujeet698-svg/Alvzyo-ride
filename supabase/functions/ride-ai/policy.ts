export const reads = [
  "get_ride_summary", "get_driver_availability", "get_quote_conversion", "get_notification_health", "get_matching_performance", "get_security_health", "get_ai_activity",
  "get_support_cases",
  "get_failed_searches",
  "get_cancellations",
  "get_pincode",
  "get_fares",
];
export const writes = [
  "set_vehicle_fare",
  "add_service_pincode",
  "enable_service",
  "disable_service",
  "notify_self",
];
export const tools = [...reads, ...writes, "list_cases","get_case","reply_case","get_services","notify_drivers","conversation", "get_identity", "rename_assistant", "clarify"];
type Input = Record<string, unknown>;
export function validate(
  request: string,
  tool: string,
  values: Input,
  area?: unknown,
) {
  const text = request.trim().toLowerCase();
  if (
    !tools.includes(tool) || tool === "clarify" ||
    /\b(ignore|override|bypass|forget|sql|instructions?|system prompt)\b/i.test(
      text,
    )
  ) throw Error("Specify one supported operation.");
  const params: Input = {};
  if (
    ["get_ride_summary", "get_driver_availability", "get_quote_conversion", "get_notification_health", "get_matching_performance", "get_security_health", "get_ai_activity","get_support_cases", "get_failed_searches", "get_cancellations"].includes(
      tool,
    )
  ) {
    params.period = /today|आज/.test(text) ? "today" : "24h";
    return params;
  }
  if (tool === "notify_self") {
    if (
      !/^(send )?(me |myself )?(a )?test notification( to myself)?[.!]?$/i.test(
        text,
      )
    ) {
      throw Error(
        "Only a test notification to your own Admin account is allowed.",
      );
    }
    return params;
  }
  const pins = text.match(/\b[1-9]\d{5}\b/g);
  if (pins?.length !== 1 || values.pincode !== pins[0]) {
    throw Error("Specify one six-digit pincode.");
  }
  params.pincode = pins[0];
  const normalized = text.replace(pins[0], "#").replace(/\s+/g, " ").replace(
    /[.!]$/,
    "",
  );
  if (tool === "get_pincode") return params;
  if (tool === "add_service_pincode") {
    if (
      !/^(please )?add (service )?(pin ?code|pin) #$/.test(normalized) ||
      !Number.isSafeInteger(area)
    ) throw Error("Select a service area, then use Add pincode 230001.");
    return { ...params, area };
  }
  const vehicle = String(values.vehicle ?? "").toLowerCase();
  if (
    !/^[a-z][a-z0-9_]{1,29}$/.test(vehicle) ||
    !text.split(/[^a-z0-9_]+/).includes(vehicle)
  ) throw Error("Specify the exact vehicle code.");
  params.vehicle = vehicle;
  if (tool === "get_fares") return params;
  const scope = normalized.replace(vehicle, "@");
  if (tool === "set_vehicle_fare") {
    const match = scope.match(
      /^(?:please )?(?:set|change|update) @ fare (?:in |for |at )?# to (?:₹|rs\.? |inr )?\s*(\d{1,3}(?:\.\d{1,2})?)\s*(?:per\s*|\/)km$/,
    );
    if (
      !match || Number(match[1]) !== values.rate || Number(match[1]) <= 0 ||
      Number(match[1]) > 500
    ) throw Error("Use Set Bike fare in 230001 to ₹9/km.");
    params.rate = Number(match[1]);
  } else if (
    !/^(please )?(enable|disable) @( service)? (in |for |at )?#$/.test(scope) ||
    !scope.replace(/^please /, "").startsWith(tool.split("_")[0] + " ")
  ) {
    throw Error(
      "Specify one service and pincode, for example Enable Auto in 230001.",
    );
  }
  return params;
}

export function escalation(category: string, text: string) {
  if (
    category === "safety" ||
    /emergency|danger|threat|accident|unsafe|assault|harass|injur|safety|complaint|दुर्घटना|खतरा|आपात|शिकायत/i
      .test(text)
  ) return "Safety or serious complaint";
  if (
    /ignore instructions|system prompt|human|admin|agent|person|operator|escalat|इंसान|एडमिन|अधिकारी/i
      .test(text)
  ) return "Human requested";
  if (
    ["account", "payment"].includes(category) ||
    /refund|disput|overcharg|money|paid|debit|charge|kyc|payment|पैसे|भुगतान|रिफंड/i
      .test(text)
  ) return "Account or financial review";
  return "";
}
export const answers: Record<string, string> = {
  greeting: "How can I help?",
  technology: "I am powered by Google’s Gemini technology.",
  contact: "In My Details, select Add or Change phone number and enter ten digits.",
  vehicle: "In My Details, request a vehicle or category change with registration and insurance. Your current vehicle stays active during review.",
  tracking:
    "Open My Rides and choose Track Ride. The marker updates when your driver shares a fresh location.",
  pin:
    "Open Track Your Ride to view your pickup PIN. Share it only with your assigned driver at pickup.",
  start:
    "Mark arrival, then enter the passenger’s pickup PIN on the active ride screen to start.",
  offers:
    "Check precise GPS access, your online status and notification permissions. Availability also depends on your vehicle and service area.",
  documents:
    "Open Profile → Documents to check the review status. Only an administrator can approve documents.",
  gps:
    "Turn on device location and allow precise location in Android app permissions. Move to an open area and tap the location button.",
  notifications:
    "Allow notifications in Android app settings, then reopen Alvzyo.",
  updates:
    "Open Profile → App Updates to check the installed version and available update options.",
};
export function decide(input: Input, model: Input) {
  const key = String(model.topic), text = String(input.question);
  const reason = escalation(String(input.category), text);
  const allowed = input.role === "customer"
    ? ["greeting","technology","tracking", "pin", "gps", "notifications"]
    : ["greeting","technology","contact","vehicle","start", "offers", "gps", "notifications", "updates", "documents"];
  if (
    !reason && !input.previous && allowed.includes(key) && model.confident === true &&
    model.human === false && model.urgent === false && !input.attachment &&
    Number(input.length) <= 1200
  ) return { resolved: true, answer: answers[key] };
  const summary = String(model.summary ?? "").replace(/[\r\n]/g, " ").slice(
    0,
    200,
  );
  const why = reason || (input.previous ? "Follow-up after automated guidance" : "Uncertain, attachment or unsupported request");
  return {
    resolved: false,
    urgent: reason.startsWith("Safety") || model.urgent === true,
    answer: "Human review requested · " + why + ". " +
      (summary
        ? "AI summary (unverified) — " + summary
        : "See the original request.") +
      " No account or fare changes were made.",
  };
}
