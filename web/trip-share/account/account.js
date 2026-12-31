'use strict';
const api='https://czbelhtemzklcmssumpc.supabase.co';
const apikey='sb_publishable_0es_pudIg1ghhsSciZL_Sw_LGaiO7zh';
const el=id=>document.getElementById(id);
const callback=location.origin+location.pathname;
const base64url=bytes=>btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
let bearer,account;
async function post(path,body) {
 const headers={apikey,'Content-Type':'application/json'};
 if(bearer)headers.Authorization='Bearer '+bearer;
 const response=await fetch(api+path,{method:'POST',headers,body:JSON.stringify(body),cache:'no-store',credentials:'omit',redirect:'error',signal:AbortSignal.timeout(15000)});
 const data=await response.json();
 if(!response.ok)throw Error(data.error==='ACTIVE_RIDE_EXISTS'?'Finish or cancel your active ride first.':'Unable to verify this request. Sign in again to check your status.');
 return data;
}
function hide(){for(const id of ['login','remove','choice','restore','exit'])el(id).hidden=true;}
async function run(work){
 hide();el('status').textContent='Checking your account…';
 try{await work();}catch(e){
  el('status').textContent=e.message?.startsWith('Finish or cancel')?e.message:'Could not verify your status. Sign in again before retrying.';
  el('login').hidden=false;el('exit').hidden=!bearer;
 }
}
async function show(action){
 const data=await post('/functions/v1/delete-account',{action});
 el('exit').hidden=false;
 if(data.state==='pending'){
  el('status').textContent=account+' · Recovery ends '+new Date(data.due_at).toLocaleString();
  el('restore').hidden=false;
 }else if(['none','restored'].includes(data.state)){
  el('status').textContent=account+(data.state==='restored'?' · Deletion cancelled.':' · No deletion scheduled.');
  el('choice').hidden=el('remove').hidden=false;el('confirm').checked=false;el('remove').disabled=true;
 }else if(['deleted','expired'].includes(data.state))el('status').textContent='The recovery window has ended.';
 else throw Error();
}
el('login').onclick=()=>run(async()=>{
 const verifier=base64url(crypto.getRandomValues(new Uint8Array(48)));
 sessionStorage.setItem('alvzyo-verifier',verifier);
 const challenge=base64url(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(verifier))));
 location.assign(api+'/auth/v1/authorize?'+new URLSearchParams({provider:'google',redirect_to:callback,code_challenge:challenge,code_challenge_method:'s256',prompt:'select_account'}));
});
el('confirm').onchange=()=>el('remove').disabled=!el('confirm').checked;
el('remove').onclick=()=>{if(el('confirm').checked)run(()=>show('request'));};
el('restore').onclick=()=>run(()=>show('restore'));
el('exit').onclick=async()=>{
 try{await post('/auth/v1/logout?scope=local',{});}catch{}finally{bearer=null;location.replace(callback);}
};
const code=new URLSearchParams(location.search).get('code');
history.replaceState({},'',callback);
if(window.self!==window.top)el('status').textContent='Open this page in a separate browser tab.';
else if(code)run(async()=>{
 const verifier=sessionStorage.getItem('alvzyo-verifier');
 sessionStorage.removeItem('alvzyo-verifier');
 if(!verifier)throw Error();
 const data=await post('/auth/v1/token?grant_type=pkce',{auth_code:code,code_verifier:verifier});
 if(!data.access_token)throw Error();
 bearer=data.access_token;account=data.user.email;
 await show('status');
});else el('login').hidden=false;
