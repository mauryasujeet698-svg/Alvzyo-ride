"""Verify the public build token on a fixed India sample. Never print URLs or bodies."""
import json
import os
import re
import urllib.error
import urllib.request

token = os.environ.get("MAPBOX_ACCESS_TOKEN", "").strip()
if not re.fullmatch(r"pk\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+", token):
    raise SystemExit("MAPBOX_ACCESS_TOKEN must be a public token")


def check(path, name):
    try:
        with urllib.request.urlopen(
            "https://api.mapbox.com/" + path + "access_token=" + token, timeout=15
        ) as response:
            body = response.read()
            if name == "tiles":
                valid = response.headers.get_content_type().startswith("image/") and len(body) > 100
            else:
                route = json.loads(body)["routes"][0]
                valid = route["distance"] > 0 and route["duration"] > 0 and route["geometry"]["coordinates"]
            if not valid:
                raise ValueError()
    except urllib.error.HTTPError as error:
        print(f"Mapbox {name} failed with HTTP {error.code}")
        return False
    except Exception:
        print(f"Mapbox {name} failed validation")
        return False
    print(f"Mapbox {name} verified")
    return True


tiles = check("styles/v1/mapbox/streets-v12/tiles/256/12/2967/1730?", "tiles")
directions = check("directions/v5/mapbox/driving/80.946,26.846;81.004,26.856?overview=full&geometries=geojson&", "directions")
if not (tiles and directions):
    raise SystemExit(1)

# Public synthetic location. Never log request URLs, session IDs or tokens.
import time
import uuid
from urllib.parse import urlencode
for query in ['Teleperformance','Teleperformance Lucknow','Teleperformance Noida','V Mart','V-Mart','Chilbila','railway station','hospital','bus station','India Gate']:
    params=dict(q=query,country='IN',language='en',proximity='81.99,25.92',limit=10,session_token=str(uuid.uuid4()),access_token=token)
    start=time.monotonic()
    try:
        with urllib.request.urlopen('https://api.mapbox.com/search/searchbox/v1/suggest?'+urlencode(params),timeout=6) as response:
            rows=json.load(response)['suggestions']
            print('SearchBox',query,round(1000*(time.monotonic()-start)),[(r.get('name'),r.get('place_formatted'),r.get('distance')) for r in rows])
    except urllib.error.HTTPError as error:
        print('SearchBox',query,error.code)
        if error.code in (401,403,429): break
    except Exception:
        print('SearchBox',query,'unavailable')
