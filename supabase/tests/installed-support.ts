import assert from "node:assert/strict";
Deno.env.set("SUPABASE_URL", "https://mock.invalid");
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "local-fixture");
let handle: any;
Deno.serve = ((fn: any) => {
  handle = fn;
}) as any;
let question = "refund", role = "customer", previous = "", waiting = false;
const uid = crypto.randomUUID(), ticket = crypto.randomUUID();
let answers: any[] = [];
const calls: string[] = [];
globalThis.fetch = async (input, init) => {
  const path =
    new URL(input instanceof Request ? input.url : String(input)).pathname;
  calls.push(path);
  if (path === "/rest/v1/rpc/assistant_health") return Response.json({});
  if (path === "/auth/v1/user") return Response.json({ id: uid });
  if (path === "/rest/v1/rpc/ride_ai_gateway") {
    const { actor_id, op, args } = JSON.parse(String(init?.body));
    assert.equal(actor_id,uid);
    assert.equal(args.role,role);
    assert.equal(args.topic,"tracking");
    assert.equal(args.source,ticket);
    assert.ok(op==="recall"||op==="personal");
    return Response.json(op==="personal"?{verified:[{status:"in_progress",notes:"private"}]}:{memory:{}});
  }
  if (path === "/rest/v1/rpc/shruti_support") {
    const { actor_id, op, args } = JSON.parse(String(init?.body));
    assert.equal(actor_id, uid);
    assert.equal(args.ticket, ticket);
    if (op === "support") {
      return Response.json({
        id: crypto.randomUUID(),
        role,
        category: "payment",
        question,
        previous,
        waiting,
      });
    }
    assert.equal(op, "reply");
    answers.push(args);
    return Response.json({ saved: true, notify: false });
  }
  throw Error("Unexpected route " + path);
};
await import("../functions/ride-ai/index.ts");
async function send(next: string) {
  question = next;
  const request = new Request("https://mock.invalid/functions/v1/ride-ai", {
    method: "POST",
    headers: { authorization: "Bearer fixture" },
    body: JSON.stringify({
      action: "support",
      ticket,
      ...(previous ? { message: crypto.randomUUID() } : {}),
    }),
  });
  const response = await handle(request);
  assert.deepEqual(await response.json(), { saved: true });
  previous = question + " / " + answers.at(-1).answer;
  return answers.at(-1);
}
assert.match((await send("refund")).answer, /cancelled/);
assert.match((await send("cancelled")).answer, /My Rides/);
assert.equal((await send("I want to speak to a person")).resolved, false);
waiting = true;
assert.match((await send("hello")).answer, /Hi/);
assert.equal((await send("My driver is drunk")).urgent, true);
role = "driver";
previous = "";
waiting = false;
assert.match((await send("refund")).answer, /What happened/);
assert.equal(calls.filter((x) => !x.endsWith("assistant_health")).length, 18);
console.log(
  "PASS installed request shape, 6 responses, no model/financial requests",
);

for (role of ["customer","driver"]) {
  const before=calls.length;
  assert.equal((await send("What's my ride status?")).answer,"Latest ride · in progress.");
  assert.equal(calls.slice(before).filter(x=>x.endsWith('ride_ai_gateway')).length,2);
}
console.log("PASS both roles answer explicit status requests without sending ride data to a model");
