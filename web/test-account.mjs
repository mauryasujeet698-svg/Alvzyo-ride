import vm from 'node:vm'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const script = readFileSync(new URL('./trip-share/account/account.js',import.meta.url),'utf8')
const elements=new Map(), store=new Map(), calls=[]
const document={getElementById(id){
 if(!elements.has(id))elements.set(id,{hidden:true})
 return elements.get(id)
}}
const el=id=>document.getElementById(id)
const window={};window.self=window;window.top=window
let redirect
const location={origin:'https://fixture.invalid',pathname:'/account/',search:'',assign:url=>redirect=new URL(url)}
const sessionStorage={setItem:(k,v)=>store.set(k,v),getItem:k=>store.get(k),removeItem:k=>store.delete(k)}
const fetch=async(url,opts)=>{
 const body=JSON.parse(opts.body)
 if(url.includes('/auth/v1/token')){
  assert.equal(body.auth_code,'testcode')
  assert.equal(body.code_verifier.length,64)
  return Response.json({access_token:'fixture',user:{email:'fixture@example.invalid'}})
 }
 assert.equal(opts.headers.Authorization,'Bearer fixture')
 calls.push(body.action)
 return Response.json(body.action==='request'?{state:'pending',due_at:'2030-01-02T03:45:00Z'}:{state:body.action==='restore'?'restored':'none'})
}
const visit=async()=>{
 vm.runInNewContext(script,{document,window,location,sessionStorage,fetch,crypto,URLSearchParams,TextEncoder,AbortSignal,btoa,history:{replaceState(){}}})
 await new Promise(resolve=>setImmediate(resolve))
}
await visit()
await el('login').onclick()
assert.equal(redirect.searchParams.get('code_challenge_method'),'s256')
assert.equal(redirect.searchParams.get('redirect_to'),'https://fixture.invalid/account/')
location.search='?code=testcode'
await visit()
assert.equal(store.size,0)
assert.deepEqual(calls,['status'])
await el('remove').onclick()
assert.equal(calls.length,1)
el('confirm').checked=true
el('confirm').onchange()
await el('remove').onclick()
await new Promise(resolve=>setImmediate(resolve))
assert.equal(el('restore').hidden,false)
await el('restore').onclick()
assert.deepEqual(calls,['status','request','restore'])
assert.equal(el('remove').disabled,true)
console.log('PASS browser sign-in, explicit confirmation, deletion request and recovery')
