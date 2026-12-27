import {
  createRemoteJWKSet,
  importPKCS8,
  importJWK,
  jwtVerify,
  SignJWT,
} from "npm:jose@6.1.0";
const jwks = createRemoteJWKSet(
  new URL("https://firebaseappcheck.googleapis.com/v1/jwks"),
);
const project = "alvzyo-ride", number = "178250171089";
export const configured = () =>
  Boolean(Deno.env.get("GEMINI_SERVICE_ACCOUNT_JSON") || (Deno.env.get("GCP_WIF_PRIVATE_JWK") && vertexIdentity()));
export const model = Deno.env.get("GEMINI_MODEL") || "gemini-3.1-flash-lite";
export async function attest(token: string | null) {
  // Firebase app IDs are public identifiers. A configured allowlist takes precedence.
  const allowed = (Deno.env.get("AI_APP_CHECK_IDS") ?? [
    "1:178250171089:android:e62083ff902a4f37dd3bf0",
    "1:178250171089:android:cdfce726b14193bddd3bf0",
    "1:178250171089:android:d2166a4207911a3add3bf0",
  ].join(",")).split(",").map((s) =>
    s.trim()
  ).filter(Boolean);
  if (!allowed?.length) return false;
  if (!token) throw Error("App Check required");
  const { payload } = await jwtVerify(token, jwks, {
    issuer: "https://firebaseappcheck.googleapis.com/" + number,
    audience: "projects/" + number,
    algorithms: ["RS256"],
    requiredClaims: ["exp", "sub", "iat"],
  });
  if (!allowed.includes(String(payload.sub))) throw Error("Unknown app");
  return ({'1:178250171089:android:e62083ff902a4f37dd3bf0':'admin','1:178250171089:android:cdfce726b14193bddd3bf0':'customer','1:178250171089:android:d2166a4207911a3add3bf0':'driver'} as Record<string,string>)[String(payload.sub)]??false;
}
function vertexIdentity() {
  const email=Deno.env.get("GEMINI_WIF_SERVICE_ACCOUNT")??"";
  return /^[a-z][a-z0-9-]{4,28}[a-z0-9]@alvzyo-ride\.iam\.gserviceaccount\.com$/.test(email)
    && !email.startsWith("alvzyo-fcm-sender@") ? email : "";
}
async function federated(email:string,raw:string){
  const jwk=JSON.parse(raw);
  const audience="//iam.googleapis.com/projects/"+number+"/locations/global/workloadIdentityPools/alvzyo-supabase-pool/providers/supabase-edge-oidc";
  const scope="https://www.googleapis.com/auth/cloud-platform";
  const key=await importJWK(jwk,"RS256");
  const jwt=await new SignJWT({}).setProtectedHeader({alg:"RS256",typ:"JWT",kid:jwk.kid})
    .setIssuer("https://czbelhtemzklcmssumpc.supabase.co/functions/v1/send-push")
    .setSubject("alvzyo-supabase-edge-gemini").setAudience(audience).setIssuedAt()
    .setExpirationTime("5m").sign(key);
  const exchange=await fetch("https://sts.googleapis.com/v1/token",{
    method:"POST",signal:AbortSignal.timeout(4000),headers:{"Content-Type":"application/json"},
    body:JSON.stringify({audience,scope,grant_type:"urn:ietf:params:oauth:grant-type:token-exchange",
      requested_token_type:"urn:ietf:params:oauth:token-type:access_token",
      subject_token_type:"urn:ietf:params:oauth:token-type:jwt",subject_token:jwt}),
  });
  if(!exchange.ok) throw Error("Vertex federation failed");
  const token=(await exchange.json()).access_token;
  const res=await fetch("https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/"+encodeURIComponent(email)+":generateAccessToken",{
    method:"POST",signal:AbortSignal.timeout(4000),
    headers:{"Content-Type":"application/json",Authorization:"Bearer "+token},
    body:JSON.stringify({scope:[scope],lifetime:"3600s"}),
  });
  if(!res.ok) throw Error("Vertex runtime authorization failed");
  const {accessToken}=await res.json();
  if(typeof accessToken!=="string") throw Error("Vertex token missing");
  cached={bearer:accessToken,expires:Date.now()+3000000};
  return accessToken;
}
let cached: { expires: number; bearer: string } | undefined;
async function access() {
  if (cached && cached.expires > Date.now()) return cached.bearer;
  const email=vertexIdentity(),jwk=Deno.env.get("GCP_WIF_PRIVATE_JWK");
  if(email && jwk) return await federated(email,jwk);
  const account = JSON.parse(
    Deno.env.get("GEMINI_SERVICE_ACCOUNT_JSON") || "{}",
  );
  if (
    account.project_id !== project || !account.private_key ||
    !account.client_email?.endsWith("@alvzyo-ride.iam.gserviceaccount.com")
  ) throw Error("Missing Vertex identity");
  const url = "https://oauth2.googleapis.com/token";
  const assertion = await new SignJWT({
    scope: "https://www.googleapis.com/auth/cloud-platform",
  }).setProtectedHeader({ alg: "RS256" }).setIssuer(account.client_email)
    .setAudience(url).setIssuedAt().setExpirationTime("10m").sign(
      await importPKCS8(account.private_key, "RS256"),
    );
  const r = await fetch(url, {
    method: "POST",
    body: new URLSearchParams({
      assertion,
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
    }),
    signal: AbortSignal.timeout(4000),
  });
  if (!r.ok) throw Error("Vertex authorization failed");
  const data = await r.json();
  cached = { bearer: data.access_token, expires: Date.now() + 3000000 };
  return cached.bearer;
}
export async function generate(
  instruction: string,
  input: unknown,
  declarations?: unknown[],
) {
  const url = "https://aiplatform.googleapis.com/v1/projects/" + project +
    "/locations/global/publishers/google/models/" + encodeURIComponent(model) +
    ":generateContent";
  const body = {
    systemInstruction: { parts: [{ text: instruction }] },
    contents: [{
      role: "user",
      parts: [{ text: JSON.stringify(input).slice(0, 5500) }],
    }],
    ...(declarations
      ? {
        tools: [{ functionDeclarations: declarations }],
        toolConfig: { functionCallingConfig: { mode: "ANY" } },
      }
      : {}),
    generationConfig: {
      temperature: 0,
      maxOutputTokens: 600,
      ...(declarations ? {} : { responseMimeType: "application/json" }),
    },
  };
  const r = await fetch(url, {
    method: "POST",
    headers: {
      Authorization: "Bearer " + await access(),
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(9000),
  });
  if (!r.ok) throw Error("Vertex request failed");
  const parts = (await r.json()).candidates?.[0]?.content?.parts?.filter((
    p: { thought?: boolean },
  ) => !p.thought);
  if (!Array.isArray(parts) || parts.length !== 1) {
    throw Error("Invalid output");
  }
  return declarations ? parts[0].functionCall : JSON.parse(parts[0].text);
}

import { providerGate } from "./policy.ts";
const gate = providerGate();
// Interactive Gemini Developer API only. Never use this key for scheduled jobs.
export const interactive = () => Boolean(Deno.env.get("GEMINI_API_KEY")?.trim());
export async function gemini(instruction:string, input:unknown) {
  const apiKey=Deno.env.get("GEMINI_API_KEY")?.trim();
  if(!apiKey) return await generate(instruction,input);
  gate.check();
  const response=await fetch("https://generativelanguage.googleapis.com/v1beta/models/"+encodeURIComponent(model)+":generateContent",{
    method:"POST",signal:AbortSignal.timeout(15000),
    headers:{"Content-Type":"application/json","x-goog-api-key":apiKey},
    body:JSON.stringify({
      systemInstruction:{parts:[{text:instruction}]},
      contents:[{role:"user",parts:[{text:JSON.stringify(input).slice(0,6500)}]}],
      generationConfig:{responseMimeType:"application/json",maxOutputTokens:768,temperature:0.2,...(model==="gemini-3.1-flash-lite"?{thinkingConfig:{thinkingLevel:"minimal"}}:{})}
    })
  });
  gate.record(response.status);
  if(!response.ok) throw Error("Gemini HTTP "+response.status);
  const parts=(await response.json()).candidates?.[0]?.content?.parts;
  const value=JSON.parse(parts?.filter((p:{thought?:boolean})=>!p.thought)
    .map((p:{text:string})=>p.text).join("") || "null");
  if(!value || typeof value!=="object" || Array.isArray(value)) throw Error("Gemini output unavailable");
  return value;
}
