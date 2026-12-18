import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;

import 'package:geocoding/geocoding.dart' as native;
import 'package:url_launcher/url_launcher.dart';
import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

export 'package:latlong2/latlong.dart';

class _CacheEntry {
  const _CacheEntry(this.value, this.expiresAt);
  final Object? value;
  final DateTime expiresAt;
}

/// OpenStreetMap tiles, Photon search, Nominatim geocoding and OSRM driving routes.
class QuickRideMaps {
  QuickRideMaps._();
  static const defaultLanguage = 'en';
  static const tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  static const _userAgent = 'AlvzyoRide/0.1 (com.alvzyo.ride.customer)';
  static final _http = http.Client();
  static final Map<String, _CacheEntry> _cache = {};
  static final Map<String, Future<dynamic>> _pending = {};
  static DateTime _nextNominatimAt = DateTime.fromMillisecondsSinceEpoch(0);
  static bool get isConfigured => true;
  static void configure() {}
  static Future<List> Function(String,LatLng)? googlePlaces;
  static Widget Function(BuildContext context, QuickRideMapView view)?
  mapWidgetOverride;

  static Future<T> _remember<T>(
    String key,
    Duration ttl,
    Future<T> Function() load,
  ) async {
    final cached = _cache[key];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now()))
      return cached.value as T;
    _cache.remove(key);
    final pending = _pending[key];
    if (pending != null) return await pending as T;
    final future = load();
    _pending[key] = future;
    try {
      final value = await future;
      _cache[key] = _CacheEntry(value, DateTime.now().add(ttl));
      if (_cache.length > 250) {
        _cache.removeWhere(
          (_, entry) => !entry.expiresAt.isAfter(DateTime.now()),
        );
        while (_cache.length > 250) {
          _cache.remove(_cache.keys.first);
        }
      }
      return value;
    } finally {
      if (identical(_pending[key], future)) _pending.remove(key);
    }
  }

  static Future<void> _nominatimSlot() async {
    final now = DateTime.now();
    final start = _nextNominatimAt.isAfter(now) ? _nextNominatimAt : now;
    _nextNominatimAt = start.add(const Duration(milliseconds: 1100));
    final wait = start.difference(now);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  static Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
  static String? _postal(String value) =>
      RegExp(r'(?<![0-9])[1-9][0-9]{5}(?![0-9])').firstMatch(value)?.group(0);

  static geo.Position? _fix;
  static LatLng? get devicePoint {
    final fix = _fix;
    return fix != null && validFix(fix)
        ? LatLng(fix.latitude, fix.longitude) : null;
  }

  static Future<geo.Position>? _acquiring, _pickupAcquisition;
  static Future<geo.Position> currentPosition({
    bool forceRefresh = false,
    bool pickup = false,
  }) {
    if (pickup) {
      return _pickupAcquisition ??= _freshFix(true).then((fix) {
        _fix = fix;
        return fix;
      }).whenComplete(() => _pickupAcquisition = null);
    }
    return _pickupAcquisition ?? (_acquiring ??= _freshFix(false).then((fix) {
    if (_fix == null || fix.timestamp.isAfter(_fix!.timestamp)) _fix = fix;
    if (kDebugMode) debugPrint('GPS ${fix.timestamp} ±${fix.accuracy} m ${fix.latitude},${fix.longitude}');
    return fix;
  }).whenComplete(() => _acquiring = null));
  }

  static bool validFix(geo.Position fix, {double maxAccuracy = 25}) {
    final age = DateTime.now().difference(fix.timestamp);
    return age >= const Duration(seconds: -2) &&
        age <= const Duration(seconds: 10) &&
        fix.accuracy > 0 &&
        fix.accuracy <= maxAccuracy &&
        fix.latitude.abs() <= 90 &&
        fix.longitude.abs() <= 180 &&
        (fix.latitude != 0 || fix.longitude != 0);
  }

  static Future<geo.Position> _freshFix(bool pickup) async {
    if (!await geo.Geolocator.isLocationServiceEnabled()) {
      throw StateError(
        'Location services are disabled. Enable GPS and try again.',
      );
    }
    var permission = await geo.Geolocator.checkPermission();
    if (permission == geo.LocationPermission.denied) {
      permission = await geo.Geolocator.requestPermission();
    }
    if (permission == geo.LocationPermission.denied ||
        permission == geo.LocationPermission.deniedForever) {
      throw StateError(
        'Location permission was not granted. You can still search for a pickup location.',
      );
    }
    if (await geo.Geolocator.getLocationAccuracy() ==
        geo.LocationAccuracyStatus.reduced) {
      throw StateError(
        'Enable Precise location in app permissions, then retry.',
      );
    }
    // A short continuous acquisition lets Android refine an initial coarse fix.
    // Keep driver foreground-service subscriptions separate from this pickup path.
    if (pickup) {
      try {
        return await geo.Geolocator.getPositionStream(
              locationSettings: geo.AndroidSettings(
                accuracy: geo.LocationAccuracy.best,
                distanceFilter: 0,
                intervalDuration: const Duration(seconds: 1),
              ),
            )
            .transform(
              StreamTransformer.fromHandlers(
                handleData: (geo.Position fix, EventSink<geo.Position> sink) {
                  if (validFix(fix)) sink.add(fix);
                },
              ),
            )
            .timeout(const Duration(seconds: 18))
            .first;
      } on TimeoutException {
        // Restart the location request once after a stalled or coarse stream.
        try {
          final retry = await geo.Geolocator.getCurrentPosition(
            locationSettings: const geo.LocationSettings(
              accuracy: geo.LocationAccuracy.best,
              timeLimit: Duration(seconds: 7),
            ),
          );
          if (validFix(retry)) return retry;
        } on TimeoutException {
          // Keep the existing accuracy and age requirements.
        }
        throw StateError('No recent GPS fix within 25 m. Check Precise location, retry outdoors or select a pickup manually.');
      }
    }
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 17)) {
      try {
        final fix = await geo.Geolocator.getCurrentPosition(
          locationSettings: geo.LocationSettings(
            accuracy: geo.LocationAccuracy.best,
            timeLimit: const Duration(seconds: 18) - clock.elapsed,
          ),
        );
        if (validFix(fix)) return fix;
      } on TimeoutException {
        break;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw StateError(
      'Waiting for accurate GPS. Move to an open area and retry or choose pickup manually.',
    );
  }

  static Stream<geo.Position> watchDriverPosition({bool active = true}) =>
      geo.Geolocator.getPositionStream(
        locationSettings: geo.AndroidSettings(
          accuracy: geo.LocationAccuracy.high,
          distanceFilter: 0,
          intervalDuration: Duration(seconds: active ? 5 : 10),
          foregroundNotificationConfig: geo.ForegroundNotificationConfig(
            notificationTitle: 'Alvzyo Driver location',
            notificationText:
                'Location is shared while you are online or completing a ride.',
            enableWakeLock: active,
          ),
        ),
      ).where((fix) => validFix(fix, maxAccuracy: 50));

  static String normalizeQuery(String text) => text.trim().toLowerCase().replaceAll(RegExp(r'[-‐‑–—]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^nearby '), '')
      .replaceAll(RegExp(r'\bjn\b'), 'junction')
      .replaceAll(RegExp(r'\bmol\b'), 'mall')
      .replaceAll('hajratganj','hazratganj')
      .replaceAll(RegExp(r'\bcharbag\b'),'charbagh');

  // Photon returns OSM places, including businesses in India. Use an owned
  // instance for production traffic. The primary search remains nationwide.
  static const _placesHost = String.fromEnvironment('PHOTON_HOST',
      defaultValue: 'photon.komoot.io');
  // Distance breaks close lexical matches without hiding intentional distant destinations.
  static double placeScore(String query, QuickRideSearchResult row, double metres) {
    String compact(String value) => value.toLowerCase().replaceAll(RegExp(r'[\s.,-]+'), '');
    final name = compact(row.name);
    final term = compact(query);
    final exact = name == term || compact(row.name.split(',').first) == term;
    final words=query.toLowerCase().split(RegExp(r'[\s-]+')).where((v)=>v.isNotEmpty);
    final address=name+compact(row.address);
    final qualified=words.length>1 && name.contains(words.first) && words.every(address.contains);
    final relevance = qualified ? 0 : exact ? 0 : name.startsWith(term) ? 2 :
        name.contains(term) ? 0.8 : compact(row.address).contains(term) ? 12 : 16;
    final km = metres / 1000;
    final distance = 10 * km / (km + 100);
    return relevance + distance + (row.resultType.isEmpty ? 0.5 : 0);
  }

  static LatLng? get _recentSearchPoint {
    final fix = _fix;
    if (fix == null || DateTime.now().difference(fix.timestamp)>const Duration(minutes:2)) return null;
    return LatLng(fix.latitude,fix.longitude);
  }

  static Future<LatLng?> _searchOrigin(LatLng? fallback) async {
    final current = devicePoint;
    if (current != null) return current;
    // Refresh a previously granted fix in parallel with typing. Never use
    // a geocoded city centre as the device position.
    try {
      final permission = await geo.Geolocator.checkPermission();
      if (permission == geo.LocationPermission.always ||
          permission == geo.LocationPermission.whileInUse) {
        final fix = await currentPosition().timeout(const Duration(milliseconds: 850));
        return LatLng(fix.latitude, fix.longitude);
      }
    } catch (_) {
      // Keep search usable with degraded GPS.
    }
    return fallback;
  }

  static Future<List<QuickRideSearchResult>> searchSuggestions({
    required String query, LatLng? proximity, String language = defaultLanguage,
    required PlaceSearch session,
  }) async {
    final pin = RegExp(r'^([+-]?\d{1,2}(?:\.\d+)?)\s*,\s*([+-]?\d{1,3}(?:\.\d+)?)$').firstMatch(query.trim());
    if (pin != null) {
      final lat = double.parse(pin[1]!);
      final lng = double.parse(pin[2]!);
      if (lat.abs()>90 || lng.abs()>180) return const [];
      return [QuickRideSearchResult(name:'Dropped pin',address:'$lat, $lng',
        point:LatLng(lat,lng),placeId:'pin:$lat,$lng',resultType:'pin')];
    }
    final q = normalizeQuery(query);
    if(q.isEmpty) return const [];

    final fallback = proximity ?? _recentSearchPoint;
    final bias = devicePoint ?? fallback;
    final key = '$q:$language:${bias?.latitude.toStringAsFixed(3)}:${bias?.longitude.toStringAsFixed(3)}';
    return session.run(key, (client) async {
      final origin = devicePoint ?? await _searchOrigin(fallback);
      Future<List<QuickRideSearchResult>> fetch(String term,{String? tag, bool local=false}) async {
        final uri = Uri.https(_placesHost, tag==null?'/api/':'/reverse', {
          if(tag==null)'q':term else ...{'osm_tag':tag,'radius':'50'}, if(tag==null)'countrycode':'IN', 'limit':tag==null?'16':'8','lang':'en',
          if(origin!=null)...{
            'lat':'${origin.latitude}', 'lon':'${origin.longitude}',
            if(tag==null)'location_bias_scale':'0.6',
            if(local)'bbox':'${origin.longitude-.23},${origin.latitude-.20},${origin.longitude+.23},${origin.latitude+.20}',
          }
        });
        final response = await client.get(uri, headers:{'User-Agent':_userAgent})
            .timeout(const Duration(seconds:6));
        if(response.statusCode!=200) throw StateError('Places unavailable');
        final features = jsonDecode(utf8.decode(response.bodyBytes))['features'] as List;
        final found = <QuickRideSearchResult>[];
        for(final f in features){
          final props = _map(f['properties']);
          if(props['countrycode']?.toString().toUpperCase()!='IN') continue;
          final coords = f['geometry']?['coordinates'];
          if(coords is! List || coords.length<2 || coords[0] is! num || coords[1] is! num) continue;
          final point = LatLng((coords[1] as num).toDouble(),(coords[0] as num).toDouble());
          final parts = {for(final field in ['name','housenumber','street','district','locality','village','city','county','state','postcode'])
            if((props[field]??'').toString().trim().isNotEmpty) props[field].toString()};
          if(parts.isEmpty) continue;
          final id = "${props['osm_type']}${props['osm_id']}";
          if(found.any((r)=>r.placeId==id || (r.name.toLowerCase()==parts.first.toLowerCase() &&
            const Distance()(point,r.point)<85))) continue;
          found.add(QuickRideSearchResult(placeId:id,point:point,name:parts.first,
            address:parts.join(', '),resultType:props['osm_value']?.toString()??'',
            postalCode:props['postcode']?.toString()));
        }
        if (origin != null) {
          double score(QuickRideSearchResult row) {
            final metres = const Distance()(origin, row.point);
            return tag != null ? metres : placeScore(q, row, metres);
          }
          found.sort((a,b) => score(a).compareTo(score(b)));
        }
        return found;
      }
      final tag=const {'hospital':'amenity:hospital','railway station':'railway:station',
        'bus station':'amenity:bus_station','airport':'aeroway:aerodrome','mall':'shop:mall'}[q];
      if(tag!=null && origin!=null){
        try{
          final nearby=await fetch(q,tag:tag);
          if(nearby.isNotEmpty) return nearby;
        }on StateError{ /* Continue with the unrestricted name query. */ }
        on TimeoutException { /* Retry with the same geographic bias. */ }
      }
      final matches=await fetch(q);
      if (matches.isEmpty && q.endsWith(' junction')) {
        return fetch(q.replaceAll(' junction',' railway station'));
      }
      if (origin != null && q.length>=3 && tag==null) {
        final compact=q.replaceAll(' ','');
        final variant=q.contains(' ') ? compact :
            (RegExp(r'^[a-z]{4,}$').hasMatch(q) ? '${q[0]} ${q.substring(1)}' : q);
        final close=matches.any((r)=>const Distance()(origin,r.point)<15000 &&
            placeScore(q,r,0)<4);
        if (!close || variant!=q && q.contains(' ')) {
          try {
            final nearby=await fetch(q,local:true);
            if(variant!=q) nearby.addAll(await fetch(variant,local:true));
            if (nearby.isEmpty && matches.isEmpty && variant!=q && q.length>=5) {
              nearby.addAll(await fetch(q.substring(0,q.length-1),local:true));
            }
            for(final row in nearby) {
              if (!matches.any((r)=>r.placeId==row.placeId ||
                (normalizeQuery(r.name).replaceAll(' ','')==normalizeQuery(row.name).replaceAll(' ','') &&
                  const Distance()(row.point,r.point)<85))) matches.add(row);
            }
          } on TimeoutException { /* Preserve global results. */ }
            on StateError { /* Local index unavailable. */ }
            on http.ClientException { /* Request cancelled or offline. */ }
        }
        double rank(QuickRideSearchResult r)=>placeScore(q,r,const Distance()(origin,r.point));
        matches.sort((a,b)=>rank(a).compareTo(rank(b)));
      } else if(matches.isEmpty && q.length>=5) {
        return fetch(q.substring(0,q.length-1));
      }
      return matches.take(8).toList();
    });
  }


  static Future<QuickRidePlace> retrieveSuggestion(
    QuickRideSearchResult suggestion,
  ) async {
    return QuickRidePlace(
    point: suggestion.point,
    name: suggestion.name,
    address: suggestion.address,
    postalCode: suggestion.postalCode ?? _postal(suggestion.address),
  );

  }

  static Future<String> reverseGeocode(
    LatLng point, {
    String language = defaultLanguage,
  }) => _remember(
    'reverse:${point.latitude.toStringAsFixed(5)}:${point.longitude.toStringAsFixed(5)}:$language',
    const Duration(minutes: 2),
    () async {
      if(kDebugMode) debugPrint('Reverse geocoding $point');
      final labels=<String>{};
      try {
        final places=await native.placemarkFromCoordinates(point.latitude,point.longitude)
          .timeout(const Duration(seconds:3));
        for(final place in places.take(3)){
          final parts=[place.subThoroughfare,place.thoroughfare,place.subLocality]
            .whereType<String>().where((x)=>x.trim().isNotEmpty && x!=place.locality);
          if(parts.isEmpty) continue;
          labels.addAll([...parts,place.locality,place.administrativeArea,place.postalCode]
            .whereType<String>().where((x)=>x.trim().isNotEmpty));
          if(_postal(labels.join(', '))!=null) return labels.join(', ');
          break;
        }
      }catch(_){ /* Online fallback below. */ }
      await _nominatimSlot();
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
        'format': 'jsonv2',
        'addressdetails': '1',
        'accept-language': language,
      });
      final response = await _http
          .get(
            uri,
            headers: const {
              'Accept': 'application/json',
              'User-Agent': _userAgent,
            },
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200)
        throw StateError(
          'OpenStreetMap address lookup failed (${response.statusCode}).',
        );
      final payload = _map(jsonDecode(response.body));
      final addr=_map(payload['address']);
      for(final k in ['house_number','road','neighbourhood','suburb','village']){
        if(addr[k] is String) labels.add(addr[k]);
      }
      if(labels.isEmpty) labels.add('GPS (${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)})');
      labels.addAll((payload['display_name']??'').toString().split(', ').where((x)=>x.isNotEmpty));
      return labels.join(', ');

    },
  );

  static Future<QuickRideRoute> drivingRoute({
    required LatLng origin,
    required LatLng destination,
    bool includeSteps = false,
    String language = "en",
  }) => _remember(
    'route:${origin.latitude.toStringAsFixed(5)}:${origin.longitude.toStringAsFixed(5)}:${destination.latitude.toStringAsFixed(5)}:${destination.longitude.toStringAsFixed(5)}:$includeSteps:$language',
    const Duration(minutes: 5),
    () async {
      final coordinates =
          '${origin.longitude},${origin.latitude};${destination.longitude},${destination.latitude}';
      final uri = Uri.https(
        'router.project-osrm.org',
        '/route/v1/driving/$coordinates',
        {
          'alternatives': 'false',
          'overview': 'full',
          'geometries': 'geojson',
          'steps': includeSteps ? 'true' : 'false',
        },
      );
      final response = await _http
          .get(
            uri,
            headers: const {
              'Accept': 'application/json',
              'User-Agent': _userAgent,
            },
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200)
        throw StateError('Route service failed (${response.statusCode}).');
      final payload = _map(jsonDecode(response.body));
      if (payload['code'] != 'Ok')
        throw StateError(
          (payload['message'] ?? 'No drivable route found.').toString(),
        );
      final routes = payload['routes'] as List<dynamic>? ?? const [];
      if (routes.isEmpty)
        throw StateError('Routing provider returned no drivable route.');
      final route = _map(routes.first);
      final geometry = _map(route['geometry']);
      final raw = geometry['coordinates'] as List<dynamic>? ?? const [];
      final points = raw
          .whereType<List<dynamic>>()
          .where((p) => p.length >= 2 && p[0] is num && p[1] is num)
          .map(
            (p) => LatLng((p[1] as num).toDouble(), (p[0] as num).toDouble()),
          )
          .toList(growable: false);
      if (points.length < 2)
        throw StateError('Routing provider returned an incomplete route.');
      final steps = <QuickRideRouteStep>[];
      if (includeSteps) {
        for (final rawLeg in route['legs'] as List<dynamic>? ?? const []) {
          for (final rawStep
              in _map(rawLeg)['steps'] as List<dynamic>? ?? const []) {
            final step = _map(rawStep);
            final maneuver = _map(step['maneuver']);
            final location = maneuver['location'] as List<dynamic>? ?? const [];
            final type = (maneuver['type'] ?? 'continue').toString().replaceAll(
              '_',
              ' ',
            );
            final modifier = (maneuver['modifier'] ?? '').toString();
            final road = (step['name'] ?? '').toString();
            var instruction = type.isEmpty
                ? 'Continue'
                : type[0].toUpperCase() + type.substring(1);
            if (modifier.isNotEmpty) instruction += ' $modifier';
            if (road.isNotEmpty) instruction += ' onto $road';
            steps.add(
              QuickRideRouteStep(
                instruction: maneuver['instruction']?.toString() ?? instruction,
                location:
                    location.length >= 2 &&
                        location[0] is num &&
                        location[1] is num
                    ? LatLng(
                        (location[1] as num).toDouble(),
                        (location[0] as num).toDouble(),
                      )
                    : null,
                distanceMeters: (step['distance'] as num?)?.toDouble() ?? 0,
                durationSeconds: (step['duration'] as num?)?.toDouble() ?? 0,
              ),
            );
          }
        }
      }
      return QuickRideRoute(
        points: points,
        distanceMeters: (route['distance'] as num).toDouble(),
        durationSeconds: (route['duration'] as num).toDouble(),
        steps: steps,
      );
    },
  );
}

gm.LatLng _googlePoint(LatLng p) => gm.LatLng(p.latitude, p.longitude);

class QuickRideMapController {
  QuickRideMapController._(this._map, this._google);
  final gm.GoogleMapController? _google;
  double _bearing = 0;
  final fm.MapController _map;
  void moveTo(LatLng point, {double? zoom}) {
    final native = _google;
    if (native != null) {
      unawaited(native.moveCamera(gm.CameraUpdate.newCameraPosition(
        gm.CameraPosition(target:_googlePoint(point),zoom:zoom ?? 15,bearing:_bearing))));
      return;
    }
    _map.move(point, zoom ?? 15);
  }

  void fitRoute(
    List<LatLng> points, {
    EdgeInsets padding = const EdgeInsets.fromLTRB(36, 175, 36, 250),
  }) {
    if (points.length >= 2) {
      final native = _google;
      if (native != null) {
        final bounds = fm.LatLngBounds.fromPoints(points);
        if(bounds.southWest == bounds.northEast) {
          moveTo(points.first);
        } else {
          unawaited(native.moveCamera(gm.CameraUpdate.newLatLngBounds(
            gm.LatLngBounds(southwest:_googlePoint(bounds.southWest),northeast:_googlePoint(bounds.northEast)),36)));
        }
        return;
      }
      final size = _map.camera.nonRotatedSize;
      if (size.height <= 0 || size.width <= 0) return;
      final fraction = (size.height * .50 / (padding.vertical + 1)).clamp(
        0.0,
        1.0,
      );
      padding = EdgeInsets.fromLTRB(
        padding.left,
        padding.top * fraction,
        padding.right,
        padding.bottom * fraction,
      );
      _map.fitCamera(
        fm.CameraFit.coordinates(coordinates: points, padding: padding),
      );
    }
  }

  void rotate(double degrees) {
    final native = _google;
    if (native != null) {
      _bearing = (-degrees) % 360;
      return;
    }
    _map.rotate(degrees);
  }
}

class PlaceSearch {
  final _recent = <String,(DateTime,List<QuickRideSearchResult>)>{};
  http.Client? _client;
  String? _key;
  Future<List<QuickRideSearchResult>>? _request;
  DateTime? _until;
  void cancel(){

    _client?.close();
    _client=null;
    _key=null;
    _request=null;
  }
  Future<List<QuickRideSearchResult>> run(String key,Future<List<QuickRideSearchResult>> Function(http.Client) load){
    final cached = _recent[key];
    if(cached!=null && DateTime.now().isBefore(cached.$1)) {
      return Future.value(cached.$2);
    }
    if(key==_key && _until!.isAfter(DateTime.now())) return _request!;
    cancel();
    final client=_client=http.Client();
    _key=key;
    _until=DateTime.now().add(const Duration(seconds:30));
    return _request=load(client).then((rows){
      if (identical(client,_client) && rows.isNotEmpty) {
        if (_recent.length >= 8) _recent.remove(_recent.keys.first);
        _recent[key]=(DateTime.now().add(const Duration(seconds:30)),rows);
      }
      return rows;
    }).catchError((Object e){
      if(identical(client,_client)) cancel();
      throw e;
    }).whenComplete(client.close);
  }
}

class QuickRideSearchResult {
  String description(LatLng? from){
    if(distanceMetres!=null) return '${(distanceMetres!/1000).toStringAsFixed(1)} km · $address';
    if(_point==null || from==null) return address;
    final km=const Distance()(from,point)/1000;
    return '${km.toStringAsFixed(1)} km · $address';
  }

  const QuickRideSearchResult({
    required this.placeId,
    required LatLng? point,
    this.distanceMetres,
    required this.name,
    required this.address,
    required this.resultType,
    this.postalCode,
  }): _point=point;

  /// Provider place identifier.
  final String placeId;
  final LatLng? _point;
  LatLng get point => _point!;
  final double? distanceMetres;
  final String name;
  final String address;
  final String resultType;
  final String? postalCode;
}

class QuickRidePlace {
  const QuickRidePlace({
    required this.point,
    required this.name,
    required this.address,
    this.postalCode,
  });
  final LatLng point;
  final String name;
  final String address;
  final String? postalCode;
}

class QuickRideRoute {
  const QuickRideRoute({
    required this.points,
    required this.distanceMeters,
    required this.durationSeconds,
    this.steps = const [],
  });
  final List<LatLng> points;
  final double distanceMeters;
  final double durationSeconds;
  final List<QuickRideRouteStep> steps;
}

class QuickRideRouteStep {
  const QuickRideRouteStep({
    required this.instruction,
    required this.location,
    required this.distanceMeters,
    required this.durationSeconds,
  });
  final String instruction;
  final LatLng? location;
  final double distanceMeters;
  final double durationSeconds;
}

class QuickRideMapView extends StatefulWidget {
  const QuickRideMapView({
    super.key,
    this.initialCenter,
    this.initialZoom = 13,
    this.showUserLocation = true,
    this.currentPosition,
    this.cameraTarget,
    this.pickup,
    this.destination,
    this.routePoints = const [],
    this.onMapCreated,
    this.onTap,
    this.followCurrentPosition = false,
    this.navigationCamera = false,
    this.scrollWithPage = false,
    this.vehicleMarker = false,
    this.vehicleIcon = Icons.directions_car_filled_rounded,
    this.recenterSignal = 0,
    this.fitRouteBottomInset = 300,
    this.userAgentPackageName = 'com.alvzyo.ride.customer',
  });
  final LatLng? initialCenter;
  final double initialZoom;
  final bool showUserLocation;
  final LatLng? currentPosition;
  final LatLng? cameraTarget;
  final LatLng? pickup;
  final LatLng? destination;
  final List<LatLng> routePoints;
  final ValueChanged<QuickRideMapController>? onMapCreated;
  final ValueChanged<LatLng>? onTap;
  final bool followCurrentPosition;
  final bool navigationCamera;
  final bool scrollWithPage;
  final bool vehicleMarker;
  final IconData vehicleIcon;
  final int recenterSignal;
  final double fitRouteBottomInset;
  final String userAgentPackageName;
  @override
  State<QuickRideMapView> createState() => _QuickRideMapViewState();
}

class _QuickRideMapViewState extends State<QuickRideMapView> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  late final fm.MapController _mapController;
  QuickRideMapController? _controller;
  bool _mapReady = false;
  bool _tileError = false;
  int _tileGeneration = 0;
  late final NetworkRecovery _recovery;
  LatLng get _initial =>
      widget.currentPosition ??
      widget.initialCenter ??
      const LatLng(25.4358, 81.8463);

  @override
  void initState() {
    super.initState();
    _recovery = NetworkRecovery(() {
      if (mounted && _tileError)
        setState(() {
          _tileError = false;
          _tileGeneration++;
        });
    });
    _mapController = fm.MapController();
  }

  void _onMapReady([gm.GoogleMapController? native]) {
    if (!mounted || _mapReady) return;
    _controller = QuickRideMapController._(_mapController,native);
    setState(() {
      _mapReady = true;
    });
    if (widget.routePoints.isEmpty && widget.cameraTarget != null) {
      _controller?.moveTo(
        widget.cameraTarget!,
        zoom: widget.navigationCamera ? 17 : 15.5,
      );
    }
    widget.onMapCreated?.call(_controller!);
  }

  List<fm.Marker> _markers() {
    final result = <fm.Marker>[];
    void add(LatLng? point, Color color, double diameter) {
      if (point == null) return;
      result.add(
        fm.Marker(
          point: point,
          width: diameter + 6,
          height: diameter + 6,
          child: Center(
            child: Container(
              width: diameter,
              height: diameter,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
                boxShadow: const [
                  BoxShadow(color: Color(0x33000000), blurRadius: 3),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final current = (widget.showUserLocation || widget.vehicleMarker)
        ? widget.currentPosition
        : null;
    if (current != null) {
      if (widget.vehicleMarker) {
        result.add(
          fm.Marker(
            point: current,
            width: 46,
            height: 46,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF145A78),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: const [
                  BoxShadow(color: Color(0x33000000), blurRadius: 6),
                ],
              ),
              child: Icon(widget.vehicleIcon, color: Colors.white, size: 25),
            ),
          ),
        );
      } else {
        add(current, const Color(0xFF2463EB), 12);
      }
    }
    final pickup = widget.pickup;
    if (pickup != null && (current == null || pickup != current)) {
      add(pickup, const Color(0xFF159B65), 16);
    }
    add(widget.destination, const Color(0xFFD94747), 16);
    return result;
  }

  @override
  void didUpdateWidget(covariant QuickRideMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final recenter =
        (oldWidget.routePoints.isNotEmpty && widget.routePoints.isEmpty) ||
        widget.recenterSignal != oldWidget.recenterSignal ||
        (widget.followCurrentPosition &&
            oldWidget.currentPosition != widget.currentPosition) ||
        widget.navigationCamera != oldWidget.navigationCamera;
    if (_mapReady && recenter) {
      final point =
          widget.cameraTarget ?? widget.currentPosition ?? widget.initialCenter;
      if (point != null)
        _controller?.moveTo(point, zoom: widget.navigationCamera ? 17 : 15.5);
    }
    if (_mapReady &&
        !widget.navigationCamera &&
        !listEquals(oldWidget.routePoints, widget.routePoints) &&
        widget.routePoints.length >= 2) {
      _controller?.fitRoute(
        widget.routePoints,
        padding: EdgeInsets.fromLTRB(36, 175, 36, widget.fitRouteBottomInset),
      );
    }
  }

  @override
  void dispose() {
    _recovery.dispose();
    _mapController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final override = QuickRideMaps.mapWidgetOverride;
    if (override != null) return override(context, widget);
    if (const bool.fromEnvironment('USE_GOOGLE_MAPS') && defaultTargetPlatform==TargetPlatform.android) {
      final current = widget.showUserLocation || widget.vehicleMarker ? widget.currentPosition : null;
      gm.Marker pin(String id, LatLng point, double hue) => gm.Marker(
          markerId:gm.MarkerId(id),position:_googlePoint(point),
          icon:gm.BitmapDescriptor.defaultMarkerWithHue(hue));
      return LayoutBuilder(builder:(context,box) {
        final inset = widget.routePoints.length<2 || widget.navigationCamera ? 0.0 :
            widget.fitRouteBottomInset.clamp(0.0,box.maxHeight*.45).toDouble();
        return gm.GoogleMap(
          initialCameraPosition:gm.CameraPosition(target:_googlePoint(_initial),zoom:widget.initialZoom),
          minMaxZoomPreference:const gm.MinMaxZoomPreference(3,19),
          onMapCreated:(controller) {
            _onMapReady(controller);
            if(!widget.navigationCamera && widget.routePoints.length>=2) _controller?.fitRoute(widget.routePoints);
          },
          padding:EdgeInsets.only(bottom:inset),
          scrollGesturesEnabled:!widget.scrollWithPage,
          mapToolbarEnabled:false,zoomControlsEnabled:false,myLocationButtonEnabled:false,
          onTap:(p)=>widget.onTap?.call(LatLng(p.latitude,p.longitude)),
          markers:{
            if(current!=null) pin('current',current,gm.BitmapDescriptor.hueBlue),
            if(widget.pickup!=null && widget.pickup!=current) pin('pickup',widget.pickup!,gm.BitmapDescriptor.hueGreen),
            if(widget.destination!=null) pin('destination',widget.destination!,gm.BitmapDescriptor.hueRed),
          },
          polylines:{
            if(widget.routePoints.length>=2) gm.Polyline(polylineId:const gm.PolylineId('route'),
              points:widget.routePoints.map(_googlePoint).toList(),color:const Color(0xFF2167D5),width:5),
          },
        );
      });
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        fm.FlutterMap(
          mapController: _mapController,
          options: fm.MapOptions(
            interactionOptions: fm.InteractionOptions(
              flags: widget.scrollWithPage
                  ? fm.InteractiveFlag.all & ~fm.InteractiveFlag.drag
                  : fm.InteractiveFlag.all,
            ),
            initialCenter: _initial,
            initialZoom: widget.initialZoom,
            minZoom: 3,
            maxZoom: 19,
            onMapReady: _onMapReady,
            onTap: (_, point) => widget.onTap?.call(point),
          ),
          children: [
            fm.TileLayer(
              key: ValueKey(_tileGeneration),
              urlTemplate: QuickRideMaps.tileUrl,
              userAgentPackageName: widget.userAgentPackageName,
              maxZoom: 19,
              errorTileCallback: (tile, error, stackTrace) {
                if (mounted && !_tileError) {
                  setState(() => _tileError = true);
                  _recovery.failed();
                }
                debugPrint(
                  'Alvzyo OSM tile request failed (${error.runtimeType}).',
                );
              },
            ),
            if (widget.routePoints.length >= 2)
              fm.PolylineLayer(
                polylines: [
                  fm.Polyline(
                    points: widget.routePoints,
                    color: const Color(0xFF2167D5),
                    strokeWidth: 5,
                  ),
                ],
              ),
            fm.MarkerLayer(markers: _markers()),
            fm.RichAttributionWidget(
              alignment: fm.AttributionAlignment.bottomRight,
              attributions: [
                fm.TextSourceAttribution('© OpenStreetMap contributors',
                  onTap: () => launchUrl(Uri.parse('https://www.openstreetmap.org/copyright'))),
              ],
            ),
          ],
        ),
        if (!_mapReady)
          const IgnorePointer(
            child: Center(child: CircularProgressIndicator()),
          ),
        if (_tileError)
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: Material(
              elevation: 2,
              color: Theme.of(context).colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  'Map tiles are temporarily unavailable. Check your connection and retry.',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Coalesces connectivity and resume events. A short retry window also
/// covers delayed DNS recovery when Android already reports Wi-Fi.
class NetworkRecovery {
  NetworkRecovery(this.retry, {Stream<List<ConnectivityResult>>? changes}) {
    _listener = AppLifecycleListener(onResume: _schedule);
    _subscription = (changes ?? Connectivity().onConnectivityChanged).listen((
      links,
    ) {
      if (links.any((link) => link != ConnectivityResult.none)) {
        _schedule();
      } else {
        _timer?.cancel();
      }
    }, onError: (Object _) {});
  }
  final VoidCallback retry;
  late final StreamSubscription<List<ConnectivityResult>> _subscription;
  late final AppLifecycleListener _listener;
  Timer? _timer;
  int _attempt = 0;
  void _schedule() {
    _timer?.cancel();
    _attempt = 0;
    _timer = Timer(const Duration(milliseconds: 750), retry);
  }

  void failed() {
    if (_attempt >= 3 || _timer?.isActive == true) return;
    _timer = Timer(Duration(seconds: 3 << _attempt++), retry);
  }

  void dispose() {
    _timer?.cancel();
    _subscription.cancel();
    _listener.dispose();
  }
}

/// Keep distant destinations available, but distinguish them from local results.
/// Only the user's explicit tap sends the search phrase to Google Maps.
class NearbySearchHelp extends StatelessWidget {
  const NearbySearchHelp({super.key, required this.query, required this.results, this.origin,this.onSelected});
  final ValueChanged<QuickRideSearchResult>? onSelected;
  final String query;
  final List<QuickRideSearchResult> results;
  final LatLng? origin;

  static Uri searchUri(String query) => Uri.https('www.google.com', '/maps/search/', {
    'api':'1', 'query':query.trim(),
  });

  Future<void> _open(BuildContext context,Uri uri) async {
    try {
      if(await launchUrl(uri,mode:LaunchMode.externalApplication)) return;
    } catch (_) { /* Show a visible retry option below. */ }
    if(context.mounted) ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content:Text('Could not open Google Maps. Try a nearby landmark.')));
  }

  Future<void> _search(BuildContext context,LatLng? point) async {
    final lookup=QuickRideMaps.googlePlaces;
    if(point==null || lookup==null) return _open(context,searchUri(query));
    final future=lookup(query.trim(),point);
    final selected=await Navigator.of(context).push<QuickRideSearchResult>(
      MaterialPageRoute(builder:(page)=>Scaffold(
        appBar:AppBar(title:const Text('Google Maps')),
        body:SafeArea(child:FutureBuilder<List>(
          future:future,
          builder:(context,snapshot){
            if(snapshot.connectionState!=ConnectionState.done) {
              return const Center(child:CircularProgressIndicator());
            }
            final found=<({QuickRideSearchResult place,String attribution})>[];
            for(final row in snapshot.data??const []){
              final location=row['location'];
              if(location?['latitude'] is! num || location?['longitude'] is! num) continue;
              found.add((place:QuickRideSearchResult(
                name:row['displayName']?['text']??query,address:row['formattedAddress']??'',
                placeId:row['id'],resultType:'google',
                point:LatLng((location['latitude'] as num).toDouble(),(location['longitude'] as num).toDouble())),
                attribution:[for(final a in row['attributions']??const []) a['provider']??''].join(' ')));
            }
            const distance=Distance();
            found.sort((a,b)=>distance(point,a.place.point).compareTo(distance(point,b.place.point)));
            const nativeMap=bool.fromEnvironment('USE_GOOGLE_MAPS');
            return ListView(padding:const EdgeInsets.all(12),children:[
              ListTile(title:Text(query),subtitle:Text(found.isEmpty ?
                (snapshot.hasError?'Search unavailable. Try Google Maps directly.':'No matches found.') :
                nativeMap?'Select a place':'Open a result in Google Maps. To use a pin, copy its coordinates and paste them into destination search.')),
              for(final item in found) ListTile(
                leading:Icon(nativeMap?Icons.place:Icons.open_in_new),
                title:Text(item.place.name),
                subtitle:Text([item.place.description(point),if(item.attribution.isNotEmpty)item.attribution].join('\n')),
                onTap:(){
                  if(nativeMap) {
                    Navigator.of(page).pop(item.place);
                  } else {
                    unawaited(_open(context,Uri.https('www.google.com','/maps/search/',{
                      'api':'1','query':item.place.name,'query_place_id':item.place.placeId,
                    })));
                  }
                }),
              TextButton(onPressed:()=>_open(context,searchUri(query)),child:const Text('Open Google Maps ↗')),
            ]);
          })))));
    if(selected!=null && context.mounted) onSelected?.call(selected);
  }

  @override
  Widget build(BuildContext context) {
    final point=QuickRideMaps.devicePoint ?? origin;
    if(query.trim().length<2 || results.firstOrNull?.resultType=='pin') return const SizedBox.shrink();
    final far=point!=null && results.isNotEmpty &&
        results.every((r)=>const Distance()(point,r.point)>25000);
    return ListTile(
      dense:true,
      leading:const Icon(Icons.travel_explore),
      title:const Text('Search in Google Maps ↗'),
      subtitle:Text(far ? 'No matches within 25 km. Paste coordinates here.' :
          'You can paste latitude, longitude here.'),
      onTap:()=>_search(context,point),
    );
  }
}
