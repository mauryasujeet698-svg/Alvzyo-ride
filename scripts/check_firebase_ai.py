"""Explicit CI smoke test with synthetic prompts and no database access."""
import json
import os
import re
from urllib import request, error

from check_firebase_config import APPS, PROJECT, validate

validate(os.environ)
project = PROJECT
failed = []
print("Direct API probe without device attestation. App Check enforcement can reject this request.")
endpoint = f"https://firebasevertexai.googleapis.com/v1beta/projects/{project}/models/gemini-3.1-flash-lite:generateContent"
for role, app in APPS.items():
    prompt = {
        "ADMIN": "I asked about Bike fares in 230001. Now: what is the fare there? Return JSON with name get_fares, pincode and vehicle.",
        "CUSTOMER": "Where can I see my pickup PIN? Pick a topic from pin, offers, unknown. Return JSON with topic.",
        "DRIVER": "Where can I see my ride requests? Pick a topic from pin, offers, unknown. Return JSON with topic."
    }[role]
    body = {"contents":[{"role":"user","parts":[{"text":prompt}]}],
            "generationConfig":{"responseMimeType":"application/json","maxOutputTokens":768,"temperature":0}}
    headers = {"x-goog-api-client":"gl-dart/5.3.0 fire/5.3.0","X-Goog-Api-Key":os.environ["FIREBASE_API_KEY"].strip(),"X-Firebase-AppId":app,"Content-Type":"application/json"}
    try:
        with request.urlopen(request.Request(endpoint,json.dumps(body).encode(),headers),timeout=20) as response:
            candidate = json.load(response)["candidates"][0]
            answer = json.loads(candidate["content"]["parts"][-1]["text"])
            valid = (answer.get("name")=="get_fares" and str(answer.get("pincode"))=="230001") if role=="ADMIN" else answer.get("topic")==("pin" if role=="CUSTOMER" else "offers")
            print("Firebase probe",role,response.status,"expected classification",valid)
        if valid:
            continue
    except error.HTTPError as exc:
        data = json.loads(exc.read()).get('error',{})
        reason = str(data.get('message','')).splitlines()[0][:300] if data.get('message') else ''
        reason = re.sub(r'[A-Za-z0-9_-]{20,}|https?://\S+','[removed]',reason)
        print('Firebase probe',role,exc.code,data.get('status'),reason)
    except Exception as exc:
        print("Firebase probe",role,type(exc).__name__)
    failed.append(role)

if failed:
    raise SystemExit("Firebase AI probe failed for " + ", ".join(failed))
