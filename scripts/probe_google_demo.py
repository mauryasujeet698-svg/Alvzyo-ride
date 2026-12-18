import json, os, urllib.request, urllib.error
key=os.environ['GOOGLE_MAPS_DEMO_KEY'].strip()
base={'Content-Type':'application/json','X-Goog-Api-Key':key}
def call(name,url,body,mask):
    try:
        req=urllib.request.Request(url,json.dumps(body).encode() if body is not None else None,{**base,'X-Goog-FieldMask':mask},method='POST' if body is not None else 'GET')
        with urllib.request.urlopen(req,timeout=15) as res:
            data=json.load(res)
            if name=='places': print(name,res.status,[(p.get('displayName',{}).get('text'),p.get('formattedAddress')) for p in data.get('places',[])])
            elif name=='geocoding': print(name,res.status,'results',len(data.get('results',[])))
            else: print(name,res.status,'routes',len(data.get('routes',[])))
    except urllib.error.HTTPError as e:
        try: reason=json.load(e).get('error',{}).get('status','HTTP_ERROR')
        except Exception: reason='HTTP_ERROR'
        print(name,e.code,reason)
    except Exception as e: print(name,type(e).__name__)
call('places','https://places.googleapis.com/v1/places:searchText',{'textQuery':'Teleperformance Lucknow','locationBias':{'circle':{'center':{'latitude':26.8467,'longitude':80.9462},'radius':50000}}},'places.displayName,places.formattedAddress')
call('geocoding','https://geocode.googleapis.com/v4/geocode/location/26.8467,80.9462',None,'results.formattedAddress')
call('routes','https://routes.googleapis.com/directions/v2:computeRoutes',{'origin':{'location':{'latLng':{'latitude':26.8467,'longitude':80.9462}}},'destination':{'location':{'latLng':{'latitude':26.8500,'longitude':80.9500}}},'travelMode':'DRIVE'},'routes.distanceMeters,routes.duration')
# Verify Map Tiles API availability independently of Places. Never log session tokens.
try:
    req=urllib.request.Request('https://tile.googleapis.com/v1/createSession',
        json.dumps({'mapType':'roadmap','language':'en-IN','region':'IN'}).encode(),base,method='POST')
    with urllib.request.urlopen(req,timeout=12) as response:
        print('tiles session',response.status,'issued',bool(json.load(response).get('session')))
except urllib.error.HTTPError as e:
    try: reason=json.load(e).get('error',{}).get('status','HTTP_ERROR')
    except Exception: reason='HTTP_ERROR'
    print('tiles session',e.code,reason)
except Exception as e: print('tiles session',type(e).__name__)
if os.getenv('CHECK_NEARBY')=='true':
    for term in ['v mart','vmart','V-Mart','Gadwara','hospital','railway station','bus station']:
        call('places','https://places.googleapis.com/v1/places:searchText',
            {'textQuery':term,'regionCode':'IN','maxResultCount':3,
             'locationBias':{'circle':{'center':{'latitude':25.88,'longitude':81.92},'radius':20000}}},
            'places.displayName,places.formattedAddress,places.location,places.id,places.attributions')
