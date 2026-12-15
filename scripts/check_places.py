"""Small opt-in public POI smoke test. Coordinates are a city test fixture."""
import json
import time
import urllib.parse
import urllib.request

queries = ['pratapgarh','hospital','railway station','hazratganj','hazratgan',
           'charbagh','lulu mall','prayagraj junction','katra ro']
for query in queries:
    params = urllib.parse.urlencode(dict(q=query, lat=25.92, lon=81.99, lang='en',
                                          limit=16,location_bias_scale=0.35,countrycode='IN'))
    request = urllib.request.Request('https://photon.komoot.io/api/?'+params,
                                      headers={'User-Agent':'AlvzyoRide/0.1'})
    with urllib.request.urlopen(request,timeout=8) as response:
        rows=json.load(response)['features']
        print(query,[(r['properties'].get('name'),r['properties'].get('city')) for r in rows[:3]])
    time.sleep(1.5)
