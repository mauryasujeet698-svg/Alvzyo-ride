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

// Product facts, never returned directly to the user.
export function guidance(role:unknown) {
  return {
    shared:"Android precise location and notification permissions, notification channels, battery restrictions, app updates. Gemini provides AI assistance. No access to private records or screenshots.",
    role:role==="driver" ?
      "My Details: 10-digit phone changes, vehicle changes require review. Offers depend on online status, service area, fresh GPS and vehicle eligibility. Documents shows approval status. Trip start requires marking arrival and entering the pickup PIN in the app. Earnings shows completed trips." :
      "My Rides: tracking, trip receipts and payment status. Pickup PIN on Track Ride is for the assigned driver at pickup only. Estimates require pickup, destination and vehicle. A ride may be linked to the support request.",
  };
}
export function checkedAnswer(value:unknown) {
  if(typeof value!=="string" || value.trim().length<2 || value.length>900 ||
    /https?:|www[.]|\b(human|escalat\w*|support team|agent)\b|इंसान|एजेंट|\d{6,}|(?:send|share|provide|tell me|enter).{0,32}(?:password|otp|card number|your pin)|(?:refund|payment|account).{0,25}(?:processed|issued|approved|credited|updated)|(?:i|we)(?:’ve|'ve| have)? (?:issued|sent|refunded|processed|approved|changed|updated|cancelled|checked your)/i.test(value))
    throw Error("Unsafe or missing Gemini reply");
  return {answer:value.trim(),resolved:true,urgent:false};
}
// Only explicit owner requests count. A repeated word in one message is one turn.
export function wantsPerson(text: string) {
  const q = text.split(/Alvzyo:/i)[0].trim();
  if (/\b(admin|agent|operator)\b/i.test(q) && !/\b(human|connect|need|want|please|speak|talk|transfer|chat|call)\b|^(admin|agent|operator)[!. ]*$/i.test(q)) return false;
  return !/\b(no|not|don't|do not|without)\b.{0,20}\b(human|agent|person|admin)\b/i.test(q) &&
    /(?:\b(?:human|agent|operator|admin|real person|support person|representative)\b|इंसान|एजेंट|अधिकारी)/i.test(q);
}

export function supportGuard(info: Input) {
  const text = String(info.question);
  const answer = (value: string) => ({resolved:true, urgent:false, answer:value});

  if ((info.category==="safety" ||
      /emergency|danger|threat|accident|unsafe|assault|harass|injur|दुर्घटना|खतरा|आपात/i.test(text))) {
    return {resolved:false,urgent:true,answer:"If you are in immediate danger, call 112 in India. Your safety report has been flagged as urgent."};
  }
  if (/unauthori[sz]ed (?:payment|debit|transaction)|fraudulent (?:charge|payment)|stolen card|बिना अनुमति पैसे/i.test(text)) {
    return {resolved:false,urgent:true,answer:"This payment dispute needs a secure review. Contact your bank immediately to protect your account. Do not share a PIN, OTP or card details."};
  }
  if (wantsPerson(text)) {
    if (Array.isArray(info.ownerHistory) && info.ownerHistory.some(x=>typeof x==="string" && wantsPerson(x))) {
      return {resolved:false,urgent:false,answer:"Your conversation is now with the support team. You can add more details here."};
    }
    return answer("I can help here. To connect with the support team, send “human” once more in this conversation.");
  }
  return null;
}

// Local read-only fallback. Never infer or propose a write when the model fails.
export function adminRead(request:string) {
  const q=request.trim().toLowerCase();
  if (/\b(set|update|edit|delete|add|change|enable|disable|increase|reduce|send)\b/.test(q)) return null;
  const pins=q.match(/\b[1-9]\d{5}\b/g) ?? [];
  const vehicles=q.match(/\b(auto|bike|car|cab|suv|sedan|mini)\b/g) ?? [];
  if (/fare|price|rate|किराया/.test(q)) {
    if(pins.length===1 && vehicles.length===1) return {name:"get_fares",args:{pincode:pins[0],vehicle:vehicles[0]}};
    return null;
  }
  if(pins.length===1 && /pin\s*code|service area/.test(q)) return {name:"get_pincode",args:{pincode:pins[0]}};
  if(/ai activity|audit history/.test(q)) return {name:"get_ai_activity",args:{}};
  if(/yesterday|last week|this month/.test(q)) return null;
  if(/failed (?:ride )?searches|unmatched rides/.test(q)) return {name:"get_failed_searches",args:{}};
  if(/security (issues|health|report)/.test(q)) return {name:"get_security_health",args:{}};
  if(/online drivers|driver availability/.test(q)) return {name:"get_driver_availability",args:{}};
  if(/support cases|support tickets/.test(q)) return {name:"get_support_cases",args:{}};
  if(/ride summary|how many (rides|trips|bookings)|(?:rides?|trips?|bookings?) (?:count|today|summary)|(?:total|count|number of) (?:completed |cancelled |failed )?(?:rides?|trips?|bookings?)|आज.*राइड/.test(q)) return {name:"get_ride_summary",args:{}};
  return null;
}

// Only explicit service commands for a single postal code can expand scope.
export function serviceScope(request:string) {
 const q=request.trim().toLowerCase().replace(/[.!]$/,"");
 const mark=q.match(/^(?:please )?mark ([1-9]\d{5}) (?:as )?(not servic[e]?able|non[- ]?serviceable|serviceable)(?: area)? for (.+)$/);
 const direct=q.match(/^(?:please )?(enable|disable) (.+?) (?:in|for|at) ([1-9]\d{5})$/);
 if(!mark&&!direct) return null;
 const scope=mark?mark[3]:direct![2];
 const all=/^all (?:vehicles?(?: categories)?|categories)$/.test(scope);
 const vehicles=all?["*"]:scope.split(/\s*,\s*|\s+and\s+/);
 if(!all && (vehicles.length<2 || vehicles.some(v=>!(/^[a-z][a-z0-9_]{1,29}$/).test(v)))) return null;
 return {tool:(mark?mark[2]==="serviceable":direct![1]==="enable")?"enable_service":"disable_service",
 params:{pincode:mark?mark[1]:direct![3],vehicles}};
}

export function resolveService(text:string, recent:string[], codes:string[]):{tool:string,params:Record<string,unknown>}|null {
 const normalize=(s:string)=>s.trim().toLowerCase().replace(/[.!]$/,"").replace(/\s+/g," ")
   .replace(/^(?:ok(?:ay)?|please|i said|i told you(?: already)?)[, ]+/, "")
   .replace(/\bservicable\b/g,"serviceable")
   .replace(/\ball categories vehicles?$/,"all categories");
 const normalized=normalize(text);
 const prev=recent.slice(-4).reverse().map(normalize);
 const categories=codes.map(x=>x.toLowerCase());
 const pins=(v:string):string[]=>v.match(/\b[1-9]\d{5}\b/g)??[];
 const last=prev.find(x=>pins(x).length>0)??"";
 const pin=pins(normalized).length===1?pins(normalized)[0]:pins(last).length===1?pins(last)[0]:null;
 if(!pin || pins(normalized).length>1) return null;
 const single=(s:string)=>s.match(/^(?:mark |make )?([a-z0-9_]+) (?:as )?(not serviceable|non[- ]?serviceable|serviceable)(?: (?:in|for|at) [1-9]\d{5})?$/);
 const pinOnly=/^[1-9]\d{5}$/.test(normalized);
 const priorCommand=prev[0]??"";
 const candidate=pinOnly && !pins(priorCommand).length ? priorCommand : normalized;
 const one=single(candidate);
 if(one && categories.includes(one[1])) return {tool:one[2]==="serviceable"?"enable_service":"disable_service",params:{pincode:pin,vehicle:one[1]}};
 if(pinOnly){
   if(/^(?:enable|disable) (?:all (?:vehicles|categories|vehicle categories)|[a-z0-9_]+)$/.test(candidate))
     return resolveService(candidate+" in "+pin,[],codes);
   return null;
 }
 const alone=normalized.match(/^([1-9]\d{5}) (?:mark |make )?(?:this )?(?:pin ?code |area )?(?:as )?(not serviceable|non[- ]?serviceable|serviceable)(?: area)? for (.+)$/);
 const command=alone?"mark "+alone[1]+" "+alone[2]+" for "+alone[3]:normalized;
 const explicit=serviceScope(command);
 if(explicit) return explicit;
 const marked=command.match(/^mark [1-9]\d{5} (?:as )?(not serviceable|non[- ]?serviceable|serviceable)(?: area)? for ([a-z0-9_]+)$/);
 if(marked && categories.includes(marked[2])) return {tool:marked[1]==="serviceable"?"enable_service":"disable_service",params:{pincode:pin,vehicle:marked[2]}};
 const all=normalized.match(/^(?:([1-9]\d{5}) and )?all (?:categories|vehicles|vehicle categories)(?: (?:in )?[1-9]\d{5})?$/);
 if(all && (!pins(priorCommand).length||pins(priorCommand)[0]===pin) && pins(priorCommand).length<=1){
   const direct=priorCommand.match(/^(enable|disable)(?: (?:all )?(?:vehicles?|categories|vehicle categories|[a-z0-9_]+))?(?: (?:in|for|at))?(?: [1-9]\d{5})?$/);
   const full=serviceScope(priorCommand);
   const verb=direct?.[1]??(full?.tool==="disable_service"?"disable":full?.tool==="enable_service"?"enable":null);
   if(verb) return serviceScope(verb+" all vehicles in "+pin);
 }
 const cmd=normalized.match(/^(enable|disable) ([a-z0-9_]+)(?: in (?:this area|this pincode|[1-9]\d{5})| there)?$/);
 if(!cmd) return null;

 const prior=categories.filter(c=>(prev[0]??"").split(/[^a-z0-9_]+/).includes(c));
 const code=cmd[2]==="it" && prior.length===1?prior[0]:cmd[2];
 if(!categories.includes(code)) return null;
 return {tool:cmd[1]+"_service",params:{pincode:pin,vehicle:code}};
}

// Per warm Edge worker. No automatic retries or additional provider calls.
export function providerGate() {
  let until = 0, status = 0;
  return {
    check(now = Date.now()) {
      if (now < until) throw Error("Gemini HTTP " + status);
    },
    record(code: number, now = Date.now()) {
      const wait = code === 429 ? 60000 : code === 503 ? 15000 : 0;
      if (wait && now + wait > until) {
        until = now + wait;
        status = code;
      }
    },
  };
}
