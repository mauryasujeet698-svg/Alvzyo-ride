import {
  createRemoteJWKSet,
  importPKCS8,
  jwtVerify,
  SignJWT,
} from "npm:jose@6.1.0";
const jwks = createRemoteJWKSet(
  new URL("https://firebaseappcheck.googleapis.com/v1/jwks"),
);
const project = "alvzyo-ride", number = "178250171089";
export const configured = () =>
  Boolean(Deno.env.get("GEMINI_SERVICE_ACCOUNT_JSON"));
export const model = Deno.env.get("GEMINI_MODEL") || "gemini-3.1-flash-lite";
export async function attest(token: string | null) {
  const allowed = Deno.env.get("AI_APP_CHECK_IDS")?.split(",").map((s) =>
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
  return true;
}
let cached: { expires: number; bearer: string } | undefined;
async function access() {
  if (cached && cached.expires > Date.now()) return cached.bearer;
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
