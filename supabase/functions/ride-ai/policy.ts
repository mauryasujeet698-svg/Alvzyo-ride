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
    "Open Android Settings → Apps → Alvzyo → Notifications. Allow notifications and turn on the relevant alert channels. Reopen the app. If alerts are still missing, tell me which ones.",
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

// Only explicit owner requests count. A repeated word in one message is one turn.
export function wantsPerson(text: string) {
  const q = text.split(/Alvzyo:/i)[0].trim();
  if (/\b(admin|agent|operator)\b/i.test(q) && !/\b(human|connect|need|want|please|speak|talk|transfer|chat|call)\b|^(admin|agent|operator)[!. ]*$/i.test(q)) return false;
  return !/\b(no|not|don't|do not|without)\b.{0,20}\b(human|agent|person|admin)\b/i.test(q) &&
    /(?:\b(?:human|agent|operator|admin|real person|support person|representative)\b|इंसान|एजेंट|अधिकारी)/i.test(q);
}

export function supportReply(info: Input, model: Input) {
  const text = String(info.question);
  const answer = (value: string) => ({resolved:true, urgent:false, answer:value});
  const reason = escalation(String(info.category), text);
  if (reason.startsWith("Safety") && (info.category==="safety" ||
      /emergency|danger|threat|accident|unsafe|assault|harass|injur|दुर्घटना|खतरा|आपात/i.test(text))) {
    return {resolved:false,urgent:true,answer:"If you are in immediate danger, call 112 in India. Your safety report has been flagged as urgent."};
  }
  if (wantsPerson(text)) {
    if (Array.isArray(info.ownerHistory) && info.ownerHistory.some(x=>typeof x==="string" && wantsPerson(x))) {
      return {resolved:false,urgent:false,answer:"Your conversation is now with the support team. You can add more details here."};
    }
    return answer("I can help here. To connect with the support team, send “human” once more in this conversation.");
  }
  if (/refund|रिफंड/i.test(text+" "+String(info.previous??""))) {
    if(info.previous) return answer("I understand you need the refund quickly. I can’t issue it here. Was the ride cancelled after payment, were you charged twice, or is a refund still pending?");
    return answer("I can help you check the charge. Open My Rides and select the trip. Was it cancelled, or did the amount differ from your receipt? Don’t share a PIN or card details.");
  }
  if (reason==="Account or financial review") return answer("Check the ride receipt and payment status in My Rides. Which amount or account detail looks wrong? Never send a PIN, OTP or card number.");
  if (info.attachment) return answer("I can’t inspect the screenshot. What message do you see, and which screen is it on?");
  const driver=info.role==="driver";
  const topics: [RegExp,string][] = [
    [/notification|alert|push message|नोटिफिकेशन/i,"notifications"],
    [/gps|location|permission|लोकेशन/i,"gps"],
    ...(driver ? [
      [/offer|ride request|no rides/i,"offers"],
      [/document|licen[cs]e/i,"documents"],
      [/vehicle|category/i,"vehicle"],
      [/phone|mobile/i,"contact"],
      [/start|pin/i,"start"],
    ] as [RegExp,string][] : [
      [/pickup pin|\bpin\b/i,"pin"],
      [/track|where.*driver|where.*ride/i,"tracking"],
    ] as [RegExp,string][]),
    [/^(?:(?:hi|hello|hey|namaste|नमस्ते)[!. ]*)+$/i,"greeting"],
  ];
  if (/still|already|didn.t work|not working yet/i.test(text) && /notification/i.test(text+" "+info.previous)) {
    return answer("Open Android Settings → Apps → Alvzyo → Battery and allow background use. Check Do Not Disturb and the individual notification channels. Which alerts are missing?");
  }
  const topic=topics.find(([pattern])=>pattern.test(text))?.[1];
  if(topic) return answer(answers[topic]);
  const approved=decide(info,model);
  if(approved.resolved) return answer(approved.answer);
  if (/fare|price|cost/i.test(text)) return answer("Choose pickup, destination and vehicle to see an estimate. For a completed ride, open its receipt in My Rides. Which fare are you checking?");
  return answer(driver ? "Which step is affected — going online, receiving offers, starting a trip or updating documents? What do you see on screen?" :
    "Are you booking, waiting for a driver or checking a completed trip? Tell me which screen you’re on and what happened.");
}

// Local read-only fallback. Never infer or propose a write when the model fails.
export function adminRead(request:string) {
  const q=request.trim().toLowerCase();
  if (/^(hi|hello|hey|help|namaste|नमस्ते)[!. ]*$/.test(q)) return {name:"conversation",args:{answer:"Hello! I can check fares, service pincodes, ride counts and AI activity. For a fare, include the vehicle and six-digit pincode."}};
  if (/\b(set|update|edit|delete|add|change|enable|disable|increase|reduce|send)\b/.test(q)) return null;
  const pins=q.match(/\b[1-9]\d{5}\b/g) ?? [];
  const vehicles=q.match(/\b(auto|bike|car|cab|suv|sedan|mini)\b/g) ?? [];
  if (/fare|price|rate|किराया/.test(q)) {
    if(pins.length===1 && vehicles.length===1) return {name:"get_fares",args:{pincode:pins[0],vehicle:vehicles[0]}};
    return {name:"conversation",args:{answer:"Please include one vehicle category and one six-digit pincode, for example Auto fare in 230502."}};
  }
  if(pins.length===1 && /pin\s*code|service area/.test(q)) return {name:"get_pincode",args:{pincode:pins[0]}};
  if(/ai activity|audit history/.test(q)) return {name:"get_ai_activity",args:{}};
  if(/yesterday|last week|this month/.test(q)) return null;
  if(/online drivers|driver availability/.test(q)) return {name:"get_driver_availability",args:{}};
  if(/support cases|support tickets/.test(q)) return {name:"get_support_cases",args:{}};
  if(/ride summary|how many (rides|trips|bookings)|(?:rides?|trips?|bookings?) (?:count|today|summary)|(?:total|count|number of) (?:completed |cancelled |failed )?(?:rides?|trips?|bookings?)|आज.*राइड/.test(q)) return {name:"get_ride_summary",args:{}};
  return null;
}
