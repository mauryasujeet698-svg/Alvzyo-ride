import { createClient } from "npm:@supabase/supabase-js@2.57.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function response(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return response(405, { error: "METHOD_NOT_ALLOWED" });

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return response(503, { error: "ACCOUNT_SERVICE_NOT_CONFIGURED" });

  const admin = createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  async function cleanup(job:{uid:string,paths:string[],support?:string[]}){
    const {uid}=job;
    const {data,error:lookup}=await admin.auth.admin.getUserById(uid);
    if(lookup && lookup.status!==404)return false;
    if(data?.user&&!data.user.deleted_at){
      const {error}=await admin.auth.admin.updateUserById(uid,{ban_duration:"876000h"});
      if(error)return false;
    }
    for(const [bucket,paths] of [["driver-documents",job.paths],["ride-support",job.support??[]]] as const){
      if(!paths.every(path=>path.startsWith(uid+"/")&&!path.split("/").includes("..")))return false;
      for(let i=0;i<paths.length;i+=100){
        const {error}=await admin.storage.from(bucket).remove(paths.slice(i,i+100));
        if(error)return false;
      }
    }
    // Remove login identities while keeping the opaque FK for protected ride records.
    if(data?.user&&!data.user.deleted_at){
      const {error}=await admin.auth.admin.deleteUser(uid,true);
      if(error)return false;
    }
    const {error}=await admin.rpc("account_cleanup_job",{p_user:uid,done:true});
    return !error;
  }
  const proof=req.headers.get("X-Cleanup");
  if(proof){
    const {data:job,error}=await admin.rpc("account_cleanup_job",{p_user:null,done:false,proof});
    if(error) return response(403,{});
    if(!job) return response(200,{});
    return response(await cleanup(job).catch(()=>false)?200:503,{});
  }
  const authorization = req.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return response(401, { error: "AUTHENTICATION_REQUIRED" });

  const authClient = createClient(url, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await authClient.auth.getUser();
  const user = data.user;
  if (error || !user) return response(401, { error: "INVALID_SESSION" });

  const body=await req.json().catch(()=>null);
  if(!body||Array.isArray(body)||typeof body!=="object")return response(400,{error:"INVALID_ACTION"});
  const action=Object.keys(body).length===0?"request":body.action;
  if(!["request","restore","status"].includes(action))return response(400,{error:"INVALID_ACTION"});
  const {data:window,error:close}=await admin.rpc("account_window",{p_user:user.id,p_action:action});
  if(close)return response(409,{error:close.message.includes("ACTIVE_RIDE_EXISTS")?"ACTIVE_RIDE_EXISTS":"ACCOUNT_NOT_ELIGIBLE"});
  return response(200,{...window,mode:"anonymized_retained_records",cleanup_pending:window.state==="pending"});
});
