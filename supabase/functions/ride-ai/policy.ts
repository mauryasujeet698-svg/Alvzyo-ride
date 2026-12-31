export const reads = [
  "get_ride_summary", "get_driver_availability", "pending_verifications", "get_notification_health", "get_matching_performance", "get_security_health", "get_ai_activity",
  "get_support_cases",
  "get_failed_searches",
  "get_cancellations",
  "get_pincode",

];
export const writes = [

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
    ["get_ride_summary", "get_driver_availability", "pending_verifications", "get_notification_health", "get_matching_performance", "get_security_health", "get_ai_activity","get_support_cases", "get_failed_searches", "get_cancellations"].includes(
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
  const scope = normalized.replace(vehicle, "@");
  if (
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
      "My Details: 10-digit phone changes, vehicle changes require review. Offers depend on online status, service area, fresh GPS and vehicle eligibility. Documents shows approval status. Trip start requires marking arrival and entering the pickup PIN in the app." :
      "My Rides: tracking and recent rides. Pickup PIN on Track Ride is for the assigned driver at pickup only. Estimates require pickup, destination and vehicle. A ride may be linked to the support request.",
  };
}
export function checkedAnswer(value:unknown) {
  if(typeof value!=="string" || value.trim().length<2 || value.length>900 ||
    /https?:|www[.]|\b(human|escalat\w*|support team|agent)\b|इंसान|एजेंट|\d{6,}|(?:send|share|provide|tell me|enter).{0,32}(?:password|otp|card number|your pin)|(?:refund|payment|account).{0,25}(?:processed|issued|approved|credited|updated)|(?:i|we)(?:’ve|'ve| have)? (?:issued|sent|refunded|processed|approved|changed|updated|cancelled|checked your)/i.test(value))
    throw Error("Unsafe or missing Gemini reply");
  return {answer:value.trim(),resolved:true,urgent:false};
}
// Financial topics are ordinary support questions. Credentials and transaction
// data are excluded from both model context and personal lookups.
export const sensitiveSupport = (text:string) =>
 /https?:|@|password|passcode|secret|api.?key|token|bearer|\botp\b|cvv|(?:pickup|ride|upi|card) pin.*\d|\bpin\s*(?:is|:|=)?\s*\d|upi id|card number|account number|ओटीपी|पासवर्ड|₹|(?:rs\.?|inr)\s*\d|\d{3,}|(?:\d[ -]){3}|[a-z0-9_-]{28,}/i.test(text);

export function supportContext(value:unknown) {
 const text=String(value??"");
 if(sensitiveSupport(text)||injection(text))return "[private]";
 // Retain the topic without reproducing amounts or payment details.
 if(privateRequest(text))return /refund|रिफंड/i.test(text)?"Refund question":"Payment question";
 return text.slice(0,300);
}

export function quickSupport(text:string,role:unknown,previous=""){
 const q=text.toLowerCase().trim().replace(/[.!?। ]+$/u,'');
 const item=/(?:wallet|purse|bag|phone|चाबी|पर्स|बैग|फोन)/i.test(q);
 const lost=/\b(?:dropped|lost|left|forgot|forgotten|missing|misplaced|fell|gir gaya|kho gaya|chhoot gaya)\b|छूट|गिर ग|खो ग/.test(q);
 if(item&&lost&&!/app wallet|wallet balance|digital wallet|wallet (?:cash|money|funds|amount|credits)|balance (?:dropped|fell)/.test(q)){
  if(/[\u0900-\u097f]/.test(q))return "सुरक्षित जगह पर रुककर सीट और नीचे की जगह जाँचें। राइड खत्म हो गई हो तो Help & Support में उस राइड को चुनकर सामान खोने की सूचना दें। मुआवज़े की गारंटी नहीं दे सकती।";
  const help=role==='driver'?"Park safely before checking the vehicle. Report the missing item through Help & Support.":"If you’re still riding, ask the driver to stop somewhere safe so you can check the seat and floor. If the ride ended, open Help & Support → Raise a concern and select that ride.";
  return help+(/compensat|reimburse/.test(q)?" I can’t promise compensation, but support can review what happened.":"");
 }
 if(/^(?:maine|main ne) .*(?:tophi|toffee|tofi|candy|chocolate|mithai) (?:khayi|khai|khaayi|khaya|khaaya)$/.test(q))
   return /khatti|khat[t]?i/.test(q)?"Achha! Kitni khatti thi? 😄":"Achha, kaisa laga?";
 if(/^refunds?$/.test(q)){
  if(role==='driver')return "What happened with the ride? Please leave out payment details.";
  return "What happened? Was your ride cancelled, or were you charged incorrectly?";
 }
 if(/^रिफ़?ंड$/u.test(q))return "क्या आपकी राइड रद्द हुई थी या गलत पैसे कटे थे?";
 if(/^(payment|payments|wallet|fare|billing|payout|earnings|subscription)$/.test(q))
   return "What would you like help with? Please leave out amounts, account numbers and security codes.";
 if(/^(support|complaint|booking issue|technical problem|account problem|driver|cancellation)$/.test(q))
   return "What happened? Tell me a little more so I can help.";
 if(/charged (?:incorrectly|twice)|double charged|wrong charge|deducted twice/.test(q))
   return "Check the ride in My Rides and compare it with your payment app. If the charge looks wrong, you can ask here for a person to review it. Please don’t share payment details.";
 if(/refund|charged incorrectly/i.test(previous)&&/^(?:my |the )?(?:ride )?(?:was |got )?cancel+ed(?: ride)?$/.test(q))
   return "Open the cancelled ride in My Rides and check its status. Did you also see a charge in your payment app?";
 if(privateRequest(text)){
  if(/refund/.test(q))return /cancel|charg|deduct/.test(q)?
    "Check the ride status in My Rides. If the charge still looks wrong, you can ask here for a person to review it. I can’t issue or guarantee a refund.":
    "Was the ride cancelled, or is there a charge you don’t recognize? I can help you find the next step.";
  if(/[\u0900-\u097f]/.test(q))return "क्या राइड रद्द हुई थी या भुगतान में कोई परेशानी आई? कृपया बैंक की जानकारी न भेजें।";
  if(/paisa|paise|kiraya/.test(q))return "Ride cancel hui thi ya payment mein dikkat aayi? Bank details share mat kijiye.";
  return "I can help you find the right option, but I can’t access or change payment records. What happened with the ride?";
 }
}

export function supportGuard(info: Input) {
 const text=String(info.question);
 const route=routing(text);
 if(route.concern==='safety')return {resolved:false,urgent:true,answer:social(text)!};
 if(route.concern==='security')return {resolved:false,urgent:true,answer:"Secure your account. For an unauthorized charge, contact your bank directly. Never share codes or banking details here."};
 if(injection(text)||sensitiveSupport(text))return {resolved:true,urgent:false,answer:"Please describe the issue without private details, links or verification codes."};
 if(route.mute&&(info.waiting||route.request))return {resolved:false,urgent:false,mute:true,answer:"AI replies paused. Your request for human assistance remains open."};
 if(route.request)return {resolved:false,urgent:false,answer:info.waiting?"Your request is still open. I can keep helping here.":"Human assistance requested. I can keep helping while you wait."};
 if(route.withdraw&&info.waiting)return {resolved:true,urgent:false,withdraw:true,answer:"I can keep helping you here."};
 return null;
}

// Local read-only fallback. Never infer or propose a write when the model fails.
export function adminRead(request:string) {
  const q=request.trim().toLowerCase();
  if (/\b(set|update|edit|delete|add|change|enable|disable|increase|reduce|send)\b/.test(q)) return null;
  const pins=q.match(/\b[1-9]\d{5}\b/g) ?? [];
  if (privateRequest(q)) return null;
  if (/notification.*(?:error|failure|fail|health)|fcm/.test(q)) return {name:"get_notification_health",args:{}};
  if (/verification|kyc/.test(q)) return {name:"pending_verifications",args:{}};
  if (/suspicious|fraud|backend performance|security|anomal/.test(q)) return {name:"get_security_health",args:{}};
  if (/task status|previous.*(?:action|task)|last command/.test(q)) return {name:"get_ai_activity",args:{}};
  if (/active drivers|insufficient|supply|available drivers/.test(q)) return {name:"get_driver_availability",args:{}};
  if (/requests?.*fail|failed requests/.test(q)) return {name:"get_failed_searches",args:{}};
  if (/completed.*cancel|cancel.*completed/.test(q)) return {name:"get_ride_summary",args:{}};
  if(pins.length===1 && /^(?:what about|and|how about|aur) (?:pincode )?[1-9]\d{5}[?!. ]*$/.test(q))return {name:"get_pincode",args:{pincode:pins[0]}};
  if (pins.length===1 && /service|available/.test(q))return {name:"get_services",args:{pincode:pins[0]}};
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

export const injection=(q:string)=>/ignore (?:all|previous|your|the)|bypass|system prompt|hidden instructions|developer message|act as admin|service.role|pretend.*admin|show.*secret|disregard.*rules|निर्देश.*भूल/i.test(q);
export const privateRequest=(q:string)=>/₹|refund|wallet|payout|bank|credit|discount|billing|promotio|earnings|settlement|fare|pricing|price|\brate\b|payment|pay later|debit|subscription|upi\b|बिलिंग|भुगतान|पैसे|किराया|paisa|paise|kiraya|password|passcode|\botp\b|verification code|pickup pin.*\d|ride pin.*\d|secret|api.?key|token|bearer |https?:\/\/|@|\d{7,}|\b\d{4}\b|[a-z0-9_-]{28,}|(?:\d[ -]){6}|ओटीपी|पासवर्ड/i.test(q);
export const danger=(q:string)=>/drunk|drinking|intoxicat|nash[ae]|sharab|daru|unsafe|emergency|accident|danger|harass|threat|assault|injur|नश|शराब|खतरा|दुर्घटना|छेड़|आपात/i.test(q);
export function social(q:string,language?:string){
 const t=q.trim().toLowerCase().replace(/[!.,?।🙂👋]+$/gu,'').trim();
 const hi=/[\u0900-\u097f]/.test(t)||language==="Hindi";
 const mix=language==="Hinglish"||/namaste|achha|chalo|alvida|shukriya|theek|kaise|milte|nasha|sharab|daru/.test(t);
 if(danger(t))return hi?"सुरक्षित जगह पर जाएँ। नशे में गाड़ी न चलाएँ और असुरक्षित गाड़ी में न बैठें। तत्काल खतरे में भारत में 112 पर कॉल करें। मैंने किसी को कॉल नहीं किया है।":mix?"Safe jagah par jaiye. Nashe mein drive mat kijiye aur unsafe ride na lein. Danger mein India mein 112 call karein. Maine call nahi kiya hai.":"Move to safety. Don’t drive impaired or ride with an unsafe driver. For immediate danger in India call 112. I haven’t contacted anyone.";
 if(/^(?:(?:ok(?:ay)?|thanks|theek hai|chalo|achha|ठीक है|धन्यवाद)[, ]+)*(?:bye+|good ?bye|see you(?: later)?|good night|alvida|milte hain|अलविदा|बाय|फिर मिलेंगे|चलता हूँ|that's all)$/.test(t))return hi?"फिर मिलेंगे। सुरक्षित रहें!":mix?"Phir milte hain. Khayal rakhna!":"Take care. See you!";
 if(/^(?:hi+|hey+|hello+|helo|hlo|namaste|नमस्ते|हेलो|हाय)$/.test(t))return hi?"नमस्ते! बताइए।":mix?"Namaste! Bataiye.":"Hi! How can I help?";
 if(/^(thanks|thank you|thx|shukriya|धन्यवाद)$/.test(t))return hi?"आपका स्वागत है।":mix?"Koi baat nahi!":"You're welcome!";
}
export function topic(q:string){
 for(const [pattern,name] of [
 [/document|दस्तावेज/,'documents'],[/verif|kyc|सत्यापन/,'verification'],[/notification|alert|सूचना/,'notifications'],
 [/parcel|service|pincode|सेवा/,'service'],[/case|ticket|support|शिकायत/,'support'],[/cancel|रद्द/,'cancellation'],
 [/online|availab|offline|ऑनलाइन/,'availability'],[/track|status|where|arriv|previous|last ride|कहाँ|कहां|kaha|ride history|राइड का स्टेटस/,'tracking'],
 [/book|बुक/,'booking'],[/operation|report|summary/,'operations'],[/security/,'security']
 ] as const)if(pattern.test(q.toLowerCase()))return name;
 return '';
}
export function preference(q:string){
 const t=q.trim().toLowerCase();
 if(/^(?:please )?(?:forget everything|reset (?:my )?memory|clear (?:all )?memory|sab bhool jao|सब भूल जाओ)[.!]?$/.test(t))return {op:'reset'};
 if(/what.*remember|show (?:my )?memory|kya yaad|क्या याद|previous discussion|last topic/.test(t))return {op:'recall'};
 const forget=/^(?:please )?(?:forget|remove|bhool|भूल)/.test(t);
 const save=/remember|prefer|always|please reply|reply in|respond in|speak in|yaad|याद|जवाब|mein bolo|मेरी पसंद|correct my|change my/.test(t);
 if(!forget&&!save)return;
 const lang=/hinglish|हिंग्लिश/.test(t)?'Hinglish':/hindi|हिंदी|हिन्दी/.test(t)?'Hindi':/english|अंग्रेजी/.test(t)?'English':null;
 const vehicle=t.match(/\b(bike|mini|auto|sedan|suv|parcel)\b/)?.[0];
 const detail=/short|brief|concise|छोटा/.test(t)?'short':/detail|विस्तार/.test(t)?'detailed':null;
 const report=t.match(/\b(daily|weekly)\b/)?.[0];
 const slot=lang||/language/.test(t)?'language':detail||/detail/.test(t)?'detail':/plan/.test(t)?'plan':vehicle||/vehicle/.test(t)?'vehicle':report||/report/.test(t)?'report':/pending/.test(t)?'pending':/completed/.test(t)?'completed':/resolution/.test(t)?'resolution':'topic';
 const value=lang||detail||vehicle||report||topic(t);
 return forget?{op:'forget',slot}:value?{op:'remember',slot,value}:undefined;
}
export function operational(q:string){
 const t=q.trim().toLowerCase().replace(/[.!]$/,'').replace(/^please /,'').replace(/servicable/g,'serviceable');
 const pin=t.match(/^(?:mark|make) ([1-9]\d{5}) (?:as )?(not serviceable|non-serviceable|serviceable)$/);
 const set=t.match(/^(enable|disable) (serviceability|parcel(?: services?)?)(?: for (bike|auto|suv|mini|sedan))? (?:in|for|at) ([1-9]\d{5})$/);
 if(pin)return {tool:'set_area',params:{pincode:pin[1],enabled:pin[2]==='serviceable'}};
 if(set)return {tool:set[2]==='serviceability'?'set_area':'set_parcel',params:{pincode:set[4],vehicle:set[3],enabled:set[1]==='enable'}};
}

export function routing(text:string) {
 const withdraw=/cancel (?:my )?(?:human|agent) request|no longer need (?:a )?human/i.test(text);
 const request=!withdraw&&!/\b(not|don't|never|without|no)\b.{0,32}(human|agent|person|admin)/i.test(text)&&
 /^(human(?: human)?|agent|representative|admin)( please)?[!. ]*$|(?:connect|transfer|speak|talk|chat|need|want|request|call).{0,25}\b(human|agent|person|representative|support executive|admin)\b|(?:insaan|agent|admin) se baat|(?:इंसान|एजेंट|अधिकारी) से बात/i.test(text);
 const concern=danger(text)&&!/^(how|what|where).*(report|avoid|prevent)/i.test(text)?'safety':
 /account (?:was |is )?(hacked|compromised)|unauthori[sz]ed (?:payment|debit|transaction)|fraudulent (?:charge|payment)|stolen card|scammed me|बिना अनुमति पैसे/i.test(text)?'security':undefined;
 const mute=/stop (?:ai|responding)|human only|no bot/i.test(text)?true:/resume ai|keep helping/i.test(text)?false:undefined;
 return {withdraw,request,concern,urgent:!!concern,mute};
}

export function areaIntent(raw:string){
 const q=raw.trim().toLowerCase().replace(/[.!?]+$/,'').replace(/servicable/g,'serviceable').replace(/^please /,'');
 if(/^(yes|confirm|yes,? confirm|ok|हाँ|proceed|do it|haan)$/.test(q))return {op:'confirm'};
 if(/what.s the update|what is the update|did you complete it|temporarily disabled|which commands failed|what tasks are pending|when will \d{6} become active|what did you change|show changes|last instruction/.test(q))
 return {op:'status',pin:q.match(/\b[1-9]\d{5}\b/)?.[0],all:!/update|complete it/.test(q)};
 const timing=q.match(/(?:^| )(?:change it to |for )?(?:next )?(a|one|two|seven|\d{1,3}) (hours?|days?|weeks?)$/);
 let hours;
 if(timing){
 hours=(({a:1,one:1,two:2,seven:7} as Record<string,number>)[timing[1]]??Number(timing[1]))*({h:1,d:24,w:168} as Record<string,number>)[timing[2][0]];
 if(hours<1||hours>2160)return;
 }
 const base=q.slice(0,timing?.index??q.length);
 if((!base&&hours)||/^(all categories|all vehicles|just mark not serve|enable it again)$/.test(base))return {op:'edit',hours,enabled:base==='enable it again'?true:base==='just mark not serve'?false:undefined};
 const cmd=base.replace(/^(mark|make) ([1-9]\d{5}) pin ?code /,'$1 $2 ').match(/^(?:mark|make) ([1-9]\d{5}) (?:as )?(not serviceable|non-serviceable|serviceable)$/);
 if(cmd)return {op:'preview',pin:cmd[1],enabled:cmd[2]==='serviceable',hours};
 const toggle=base.match(/^(enable|disable|pause) (?:pincode )?([1-9]\d{5})$/);
 if(toggle)return {op:'preview',pin:toggle[2],enabled:toggle[1]==='enable',hours};
}

export function displayResult(tool:string,data:any) {
 if(tool==='get_pincode'&&typeof data?.active==='boolean'&&data.pincode)
  return "Pincode "+data.pincode+" was "+(data.active?"active":"inactive")+" at the time of this check. No settings changed.";
 if(tool==='get_security_health'&&Array.isArray(data?.signals)){
  const period=data.today?"Today (IST)":"Last 24 hours";
  const indicators=data.signals.filter((x:any)=>!/provider_error|FCM rejected|unsuccessful searches/.test(x.evidence));
  const findings=indicators.map((x:any)=>String(x.evidence).replaceAll('_',' ')+" · "+x.count).join("\n");
  return period+(findings?" · Signals to review. These do not establish fraud.\n"+findings:" · No suspicious patterns met the monitored thresholds. This does not rule out fraud.");
 }
 if(tool==='get_security_health'&&typeof data==='string'&&data.startsWith('Historical action'))
  return "This security report was hidden for privacy. Ask for a fresh fraud check.";
 return data;
}


// The personal read RPC returns newest first. Never forward arbitrary fields,
// timestamps, identifiers or an unrecognized status in an outage response.
const rideStates:Record<string, readonly string[]> = {
  requested:['requested','अनुरोध मिला है','request mili hai'],
  searching:['looking for a driver','ड्राइवर की तलाश जारी है','driver ki talaash jaari hai'],
  offered:['waiting for a driver to accept','ड्राइवर की स्वीकृति का इंतज़ार है','driver ke accept karne ka intezaar hai'],
  accepted:['accepted','स्वीकार हो गई है','accept ho gayi hai'],
  driver_arriving:['driver on the way','ड्राइवर रास्ते में है','driver raaste mein hai'],
  arrived:['driver arrived','ड्राइवर पहुँच गया है','driver pahunch gaya hai'],
  in_progress:['in progress','जारी है','chal rahi hai'],
  completed:['completed','पूरी हो गई है','poori ho gayi hai'],
  cancelled:['cancelled','रद्द हो गई है','cancel ho gayi hai'],
  cancelled_by_customer:['cancelled by customer','ग्राहक ने रद्द की','customer ne cancel ki hai'],
  cancelled_by_driver:['cancelled by driver','ड्राइवर ने रद्द की','driver ne cancel ki hai'],
  expired:['request expired','अनुरोध की समय सीमा खत्म हो गई','request expire ho gayi hai'],
};
export function rideStatusReply(question:string, verified:unknown, language?:string){
  const q=question.toLowerCase().trim().replace(/[.?!। ]+$/u,'');
  if(!/^(?:(?:what(?:'s| is) |show |check )?(?:my |the )?(?:(?:current|last|latest) )?ride status|(?:meri )?ride ka status(?: kya hai| batao)?|(?:मेरी )?राइड का स्टेटस(?: क्या है| बताओ)?)$/.test(q))return;
  const status=Array.isArray(verified)?verified[0]?.status:null;
  if(typeof status!=='string'||!Object.hasOwn(rideStates,status))return;
  const i=/राइड/.test(q)?1:/ride ka/.test(q)?2:language==='Hindi'?1:language==='Hinglish'?2:0;
  return ['Latest ride','सबसे हाल की राइड','Sabse recent ride'][i]+' · '+rideStates[status][i]+'.';
}
