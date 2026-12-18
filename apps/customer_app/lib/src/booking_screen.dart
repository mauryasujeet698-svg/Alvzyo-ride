import '../customer_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'collapsible_map_sliver.dart';

class RidePoint {
  const RidePoint({
    required this.longitude,
    required this.latitude,
    required this.address,
    this.pincode,
    this.fixTime,
  });
  final double longitude;
  final double latitude;
  final String address;
  final String? pincode;
  final DateTime? fixTime;

  Map<String, dynamic> toJson() => {
    'longitude': longitude,
    'latitude': latitude,
    'address': address,
    'pincode': pincode,
  };
}

class CustomerBookingScreen extends StatefulWidget {
  const CustomerBookingScreen({
    super.key,
    this.initialPickup,
    this.initialDestination,
    this.initialVehicleCategoryId,
    this.initialVehicleCategoryCode,
  });
  final RidePoint? initialPickup;
  final RidePoint? initialDestination;
  final int? initialVehicleCategoryId;
  final String? initialVehicleCategoryCode;
  @override
  State<CustomerBookingScreen> createState() => _CustomerBookingScreenState();
}

class _CustomerBookingScreenState extends State<CustomerBookingScreen> {
  final _pin = TextEditingController();
  final _locationSearch = TextEditingController();
  Timer? _locationSearchDebounce;
  List<QuickRideSearchResult> _locationSuggestions = const [];
  bool _editingLocation = false;
  bool _searchingLocation = false;
  QuickRideMapController? _mapController;
  RidePoint? _pickup;
  RidePoint? _destination;
  List<Map<String, dynamic>> _categories = [];
  int? _categoryId;
  String _rideMode = 'private';
  int _passengerCount = 1;
  int _sharedAutoCapacity = 3;
  bool _selectPickup = true;
  bool _busy = false;
  bool _loadingCategories = true;
  String? _error;
  Map<String, dynamic>? _quote;
  List<Map<String, dynamic>> _serviceQuotes = [];
  Map<String, dynamic>? _booking;
  Map<String, dynamic>? _sharedAuto;
  List<LatLng> _previewRoutePoints = const [];
  bool _loadingPreviewRoute = false;
  int _mapRecenterSignal = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            !_editingLocation &&
            _booking == null &&
            (_pickup == null || (_pickup?.fixTime!=null && QuickRideMaps.devicePoint==null)))
          unawaited(_tryCurrentLocation(fresh: true));
      },
    );
    _recovery = NetworkRecovery(_recover);
    _pickup = widget.initialPickup;
    _destination = widget.initialDestination;
    _pin.text = widget.initialPickup?.pincode ?? '';
    _selectPickup = _pickup == null;
    if (_pickup == null) {
      _loadingCategories = false;
      unawaited(_tryCurrentLocation());
    } else {
      unawaited(_loadCategories());
    }
    if (_pickup != null && _destination != null)
      unawaited(_refreshPreviewRoute());
  }

  @override
  void dispose() {
    _places.cancel();
    _lifecycle.dispose();
    _recovery.dispose();
    _pin.dispose();
    _locationSearch.dispose();
    _locationSearchDebounce?.cancel();
    super.dispose();
  }

  late final AppLifecycleListener _lifecycle;
  bool _gpsInvalid = false;
  late final NetworkRecovery _recovery;
  bool _failedCategories = false,
      _failedQuotes = false,
      _failedPreview = false,
      _locating = false;
  String? _failedSearch;
  LatLng? _failedFix;
  bool get _parcelOnly => widget.initialVehicleCategoryCode == 'parcel';

  void _recover() {
    if (!mounted) return;
    if (_busy || _locating) {
      _recovery.failed();
      return;
    }
    final fix = _failedFix;
    if (fix != null && !_editingLocation) {
      unawaited(
        _setPoint(
          longitude: fix.longitude,
          latitude: fix.latitude,
          pickup: true,
          moveCamera: true,
        ),
      );
      return;
    }
    if (_failedSearch == _locationSearch.text && _editingLocation) {
      unawaited(_loadLocationSuggestions(_locationSearch.text, ++_searchEpoch));
    }
    if (_failedPreview) unawaited(_refreshPreviewRoute());
    if (_failedCategories) {
      unawaited(_loadCategories());
    } else if (_failedQuotes &&
        QuickRideAuth.currentUser != null &&
        _quote == null &&
        _booking == null) {
      unawaited(_getQuote());
    }
  }

  int _categoryEpoch = 0;
  Future<void> _loadCategories({bool autoQuote = true}) async {
    _failedCategories = _failedQuotes = false;
    if (mounted) setState(() => _loadingCategories = true);
    final epoch = ++_categoryEpoch;
    try {
      final pickupPincode = _pin.text.trim().isNotEmpty
          ? _pin.text.trim()
          : (_pickup?.pincode ??
                RegExp(
                  r'(?<![0-9])[1-9][0-9][0-9][0-9][0-9][0-9](?![0-9])',
                ).firstMatch(_pickup?.address ?? '')?.group(0) ??
                '');
      if (!RegExp(
        r'^[1-9][0-9][0-9][0-9][0-9][0-9]$',
      ).hasMatch(pickupPincode)) {
        if (!mounted) return;
        setState(() {
          _categories = [];
          _serviceQuotes = [];
          _loadingCategories = false;
          _error =
              'We could not read the pickup pincode. Choose a pickup inside a configured service area.';
        });
        return;
      }
      _pin.text = pickupPincode;
      final pincode = await QuickRideBackend.client
          .from('service_area_pincodes')
          .select('id')
          .eq('pincode', pickupPincode)
          .eq('is_active', true)
          .maybeSingle();
      if (!mounted || epoch != _categoryEpoch) return;
      if (pincode == null) {
        if (!mounted) return;
        setState(() {
          _categories = [];
          _serviceQuotes = [];
          _loadingCategories = false;
          _error =
              'Alvzyo Ride is not active in pickup pincode ' +
              pickupPincode +
              ' yet.';
        });
        return;
      }
      final mappingsQuery = QuickRideBackend.client
          .from('service_area_pincode_vehicles')
          .select(
            'vehicle_categories!inner(id,code,name,description,sort_order)',
          )
          .eq('pincode_id', (pincode['id'] as num).toInt())
          .eq('vehicle_categories.is_active', true)
          .eq('is_enabled', true);
      final now = DateTime.now().toUtc().toIso8601String();
      final faresQuery = QuickRideBackend.client
          .from('fare_configs')
          .select('vehicle_category_id')
          .eq('pincode_id', (pincode['id'] as num).toInt())
          .eq('is_active', true);
      final [mappings, fares] = await Future.wait([
        mappingsQuery,
        faresQuery
            .lte('valid_from', now)
            .or('valid_until.is.null,valid_until.gt.$now'),
      ]);
      if (!mounted || epoch != _categoryEpoch) return;
      final fareCategoryIds = fares
          .map((row) => (row['vehicle_category_id'] as num).toInt())
          .toSet();
      final categories =
          mappings
              .where(
                (row) =>
                    row['vehicle_categories'] is Map &&
                    fareCategoryIds.contains(
                      (row['vehicle_categories']['id'] as num).toInt(),
                    ),
              )
              .map(
                (row) =>
                    Map<String, dynamic>.from(row['vehicle_categories'] as Map),
              )
              .toList()
            ..sort(
              (a, b) => ((a['sort_order'] as num?)?.toInt() ?? 0).compareTo(
                (b['sort_order'] as num?)?.toInt() ?? 0,
              ),
            );
      if (!mounted) return;
      setState(() {
        _categories = categories;
        Map<String, dynamic>? preferredCategory;
        for (final category in categories) {
          final idMatches =
              widget.initialVehicleCategoryId != null &&
              (category['id'] as num).toInt() ==
                  widget.initialVehicleCategoryId;
          final codeMatches =
              widget.initialVehicleCategoryCode != null &&
              category['code'].toString().toLowerCase() ==
                  widget.initialVehicleCategoryCode!.toLowerCase();
          if (idMatches || codeMatches) {
            preferredCategory = category;
            break;
          }
        }
        _categoryId = preferredCategory == null
            ? (categories.isEmpty
                  ? null
                  : (categories.first['id'] as num).toInt())
            : (preferredCategory['id'] as num).toInt();
        _serviceQuotes = [];
        _loadingCategories = false;
        _error = categories.isEmpty
            ? 'No vehicles with published fares are available for pickup pincode ' +
                  pickupPincode +
                  '.'
            : null;
      });
      if (autoQuote &&
          QuickRideAuth.currentUser != null &&
          _pickup != null &&
          _destination != null &&
          categories.isNotEmpty) {
        unawaited(_getQuote());
      }
    } catch (error) {
      if (mounted && epoch == _categoryEpoch)
        setState(() {
          _categories = [];
          _serviceQuotes = [];
          _loadingCategories = false;
          _failedCategories = true;
          _recovery.failed();
          _error =
              'Vehicle options are temporarily unavailable. Please try again.';
        });
    }
  }

  int? _quotingEpoch;
  void _editLocation(bool pickup) {
    if (_busy && _quotingEpoch == null) return;
    if (_quotingEpoch != null) {
      _busy = false;
      _quotingEpoch = null;
    }
    ++_pointEpoch;
    ++_searchEpoch;
    _places.cancel();
    _locationSearchDebounce?.cancel();
    _failedSearch=null;
    _searchingLocation=false;
    _locating = false;
    _failedFix = null;
    setState(() {
      ++_previewEpoch;
      _previewRoutePoints = [];
      _loadingPreviewRoute = false;
      _mapRecenterSignal++;
      _selectPickup = pickup;
      _editingLocation = true;
      _locationSearch.clear();
      _locationSuggestions = const [];
      _error = null;
    });
  }

  final _places=PlaceSearch();
  int _searchEpoch = 0;
  void _onLocationSearchChanged(String value) {
    final epoch = ++_searchEpoch;
    _places.cancel();
    _failedSearch=null;
    setState((){
      _locationSuggestions=const [];
      _searchingLocation=value.trim().isNotEmpty;
      _error=null;
    });
    _locationSearchDebounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _searchingLocation = false;
        _locationSuggestions = const [];
      });
      return;
    }
    _locationSearchDebounce = Timer(
      Duration(milliseconds: value.trim().length == 1 ? 320 : 210),
      () => _loadLocationSuggestions(value, epoch),
    );
  }

  Future<void> _loadLocationSuggestions(String value, int epoch) async {
    if (!mounted) return;
    _failedSearch = null;
    setState(() {
      _searchingLocation = true;
      _error = null;
    });
    try {
      final proximity = _pickup == null
          ? null
          : LatLng(_pickup!.latitude, _pickup!.longitude);
      final results = await QuickRideMaps.searchSuggestions(
        query: value,
        session: _places,
        proximity: _pickup?.fixTime != null &&
            DateTime.now().difference(_pickup!.fixTime!) < const Duration(minutes: 1)
            ? proximity : null,
      );
      if (!mounted || epoch != _searchEpoch || _locationSearch.text != value)
        return;
      setState(() => _locationSuggestions = results);
    } catch (_) {
      if (mounted && epoch == _searchEpoch) {
        setState(() {
          _failedSearch = value;
          _recovery.failed();
          _error = 'Location search is temporarily unavailable.';
        });
      }
    } finally {
      if (mounted && epoch == _searchEpoch)
        setState(() => _searchingLocation = false);
    }
  }

  int _pointEpoch = 0;
  Future<void> _chooseLocationSuggestion(
    QuickRideSearchResult suggestion,
  ) async {
    final epoch = ++_pointEpoch;
    _locationSearchDebounce?.cancel();
    ++_searchEpoch;
    _searchingLocation = false;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final place = await QuickRideMaps.retrieveSuggestion(suggestion);
      if (!mounted || epoch != _pointEpoch) return;
      final point = RidePoint(
        longitude: place.point.longitude,
        latitude: place.point.latitude,
        address: place.address,
        pincode: place.postalCode,
      );
      setState(() {
        if (_selectPickup) {
          _pickup = point;
          _pin.text = point.pincode ?? '';
          _mapRecenterSignal++;
        } else {
          _destination = point;
        }
        _editingLocation = false;
        _locationSearch.clear();
        _locationSuggestions = const [];
        ++_previewEpoch;
        _previewRoutePoints = [];
        _mapRecenterSignal++;
        _quote = null;
        _serviceQuotes = [];
        _booking = null;
        _sharedAuto = null;
      });
      if (_selectPickup) {
        await _loadCategories();
      }
      if (_pickup != null && _destination != null) {
        unawaited(_refreshPreviewRoute());
        if (!_selectPickup &&
            QuickRideAuth.currentUser != null &&
            _categories.isNotEmpty) {
          await _getQuote();
        }
      }
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Could not select this location. Please search again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int _previewEpoch = 0;
  Future<void> _refreshPreviewRoute() async {
    _failedPreview = false;
    final epoch = ++_previewEpoch;
    final pickup = _pickup;
    final destination = _destination;
    if (pickup == null || destination == null) {
      if (mounted && epoch == _previewEpoch)
        setState(() => _previewRoutePoints = const []);
      return;
    }
    if (mounted && epoch == _previewEpoch)
      setState(() {
        _previewRoutePoints = [];
        _loadingPreviewRoute = true;
      });
    try {
      final route = await QuickRideMaps.drivingRoute(
        origin: LatLng(pickup.latitude, pickup.longitude),
        destination: LatLng(destination.latitude, destination.longitude),
      );
      if (mounted && epoch == _previewEpoch)
        setState(() => _previewRoutePoints = route.points);
    } catch (error) {
      if (mounted && epoch == _previewEpoch) {
        _failedPreview = true;
        _recovery.failed();
      }
      // A route-preview failure should not block quote/fare retrieval.
      debugPrint(
        'Alvzyo Ride route preview unavailable (' +
            error.runtimeType.toString() +
            ').',
      );
      if (mounted && epoch == _previewEpoch)
        setState(() => _previewRoutePoints = const []);
    } finally {
      if (mounted && epoch == _previewEpoch)
        setState(() => _loadingPreviewRoute = false);
    }
  }

  Future<void> _tryCurrentLocation({bool fresh = false}) async {
    if (_locating || _busy) return;
    final epoch = ++_pointEpoch;
    _locationSearchDebounce?.cancel();
    ++_searchEpoch;
    setState(() {
      _locating = true;
      _gpsInvalid = _pickup?.fixTime != null;
      _editingLocation = false;
      _failedFix = null;
      _error = null;
    });
    try {
      final position = await QuickRideMaps.currentPosition(
        forceRefresh: fresh,
        pickup: true,
      );
      if (!mounted || epoch != _pointEpoch) return;
      await _setPoint(
        longitude: position.longitude,
        latitude: position.latitude,
        fixTime: position.timestamp,
        pickup: true,
        moveCamera: true,
      );
    } catch (error) {
      if (mounted && epoch == _pointEpoch)
        setState(() {
          _error = error is StateError
              ? error.message
              : 'Check GPS and location permission or search for pickup.';
        });
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<String> _reverseGeocode(double longitude, double latitude) {
    return QuickRideMaps.reverseGeocode(LatLng(latitude, longitude));
  }

  Future<void> _setPoint({
    required double longitude,
    required double latitude,
    required bool pickup,
    bool moveCamera = false,
    DateTime? fixTime,
  }) async {
    if (longitude < 68 || longitude > 98 || latitude < 6 || latitude > 38) {
      setState(() => _error = 'Choose a location inside India.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final epoch = ++_pointEpoch;
      _failedFix = null;
      if (pickup && moveCamera) {
        ++_categoryEpoch;
        _mapController?.moveTo(LatLng(latitude, longitude), zoom: 15);
        setState(() {
          _gpsInvalid = false;
          _pickup = RidePoint(
            fixTime: fixTime ?? _pickup?.fixTime,
            longitude: longitude,
            latitude: latitude,
            address: 'Current location',
          );
          _pin.clear();
          ++_previewEpoch;
          _loadingPreviewRoute = false;
          _failedQuotes = _failedPreview = _failedCategories = false;
          _categories = [];
          _quote = null;
          _serviceQuotes = [];
          _previewRoutePoints = [];
          _mapRecenterSignal++;
        });
      }
      final address = await _reverseGeocode(longitude, latitude);
      assert((){debugPrint('Selected point $latitude,$longitude GPS=$fixTime label=$address');return true;}());
      if (!mounted || epoch != _pointEpoch) return;
      final pincode = RegExp(
        r'(?<![0-9])[1-9][0-9]{5}(?![0-9])',
      ).firstMatch(address)?.group(0);
      final point = RidePoint(
        longitude: longitude,
        latitude: latitude,
        address: address,
        fixTime: moveCamera ? fixTime ?? _pickup?.fixTime : null,
        pincode: pincode,
      );
      setState(() {
        if (pickup) {
          _pickup = point;
          if (!moveCamera) _mapRecenterSignal += 1;
          _pin.text = pincode ?? '';
        } else {
          _destination = point;
        }
        ++_previewEpoch;
        _previewRoutePoints = [];
        _mapRecenterSignal++;
        _quote = null;
        _serviceQuotes = [];
        _booking = null;
      });
      if (pickup) unawaited(_loadCategories());
      if (_pickup != null && _destination != null)
        unawaited(_refreshPreviewRoute());
    } catch (error) {
      if (mounted && pickup && moveCamera) {
        _failedFix = LatLng(latitude, longitude);
        _recovery.failed();
      }
      if (mounted)
        setState(
          () => _error =
              'Could not look up this address. Move the pin or search by name.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<LatLng> get _quoteRoutePoints {
    if (_editingLocation || _locating) return const [];
    final geometryValue = _quote?['route_geometry'];
    if (geometryValue is! Map) return _previewRoutePoints;
    final geometry = Map<String, dynamic>.from(geometryValue);
    final rawCoordinates = geometry['coordinates'];
    if (rawCoordinates is! List) return _previewRoutePoints;
    final points = rawCoordinates
        .whereType<List>()
        .where((pair) => pair.length >= 2 && pair[0] is num && pair[1] is num)
        .map(
          (pair) =>
              LatLng((pair[1] as num).toDouble(), (pair[0] as num).toDouble()),
        )
        .toList(growable: false);
    return points.length >= 2 ? points : _previewRoutePoints;
  }

  Map<String, dynamic> _request(
    String action, {
    int? categoryId,
    String? rideMode,
    int? passengerCount,
  }) => {
    'action': action,
    'clientTime':DateTime.now().toUtc().toIso8601String(),
    if ((rideMode ?? _rideMode) == 'parcel') ...{
      'parcelDescription': _parcelDescription.trim(),
      'confirmedFare': _quote?['estimated_fare'],
    },
    'pincode': _pin.text.trim(),
    'vehicleCategoryId': categoryId ?? _categoryId,
    'rideMode': rideMode ?? _rideMode,
    'passengerCount': (rideMode ?? _rideMode) == 'shared_auto'
        ? (passengerCount ?? _passengerCount)
        : 1,
    'pickup': _pickup!.toJson(),
    'destination': _destination!.toJson(),
  };

  Future<void> _getQuote() async {
    if (QuickRideAuth.currentUser == null) {
      setState(
        () => _error = 'Sign in with Google to check fares and nearby drivers.',
      );
      try {
        await QuickRideAuth.signInWithGoogle(
          redirectTo: 'in.quickride.customer://login-callback',
        );
      } catch (error) {
        final details = error.toString().toLowerCase();
        final message =
            details.contains('canceled') || details.contains('cancelled')
            ? 'Google sign-in was cancelled. You can try again when ready.'
            : 'Google sign-in failed. Please try again.';
        if (mounted) setState(() => _error = message);
        return;
      }
      if (QuickRideAuth.currentUser == null) {
        if (mounted)
          setState(
            () => _error = 'Google sign-in did not complete. Please try again.',
          );
        return;
      }
    }
    if (_pickup == null || _destination == null) {
      setState(() => _error = 'Select both pickup and destination.');
      return;
    }
    final inferredPincode =
        _pickup!.pincode ??
        RegExp(
          r'(?<![0-9])[1-9][0-9][0-9][0-9][0-9][0-9](?![0-9])',
        ).firstMatch(_pickup!.address)?.group(0);
    if (!RegExp(
          r'^[1-9][0-9][0-9][0-9][0-9][0-9]$',
        ).hasMatch(_pin.text.trim()) &&
        inferredPincode != null) {
      _pin.text = inferredPincode;
    }
    if (!RegExp(
      r'^[1-9][0-9][0-9][0-9][0-9][0-9]$',
    ).hasMatch(_pin.text.trim())) {
      setState(
        () => _error =
            'We could not read the pickup pincode. Choose a pickup inside a configured service area.',
      );
      return;
    }
    if (_categories.isEmpty) {
      await _loadCategories(autoQuote: false);
      if (!mounted) return;
    }
    if (_categories.isEmpty) {
      setState(
        () =>
            _error = 'No vehicle categories are enabled for this pickup area.',
      );
      return;
    }

    _quotingEpoch = _pointEpoch;
    await _run(() async {
      _failedQuotes = false;
      final results = <Map<String, dynamic>>[];
      final failures = <String>[];
      final epoch = _pointEpoch;
      final categories = [..._categories];
      Future<void> fetchCategory(Map<String, dynamic> category) async {
        final id = (category['id'] as num).toInt();
        final name = category['name'].toString();
        final code = category['code'].toString().toLowerCase().replaceAll(
          RegExp(r'[^a-z0-9]'),
          '',
        );
        try {
          final response = await QuickRideBackend.invoke(
            'ride-booking',
            body: _request('quote', categoryId: id, rideMode: 'private'),
          );
          final data = Map<String, dynamic>.from(response.data as Map);
          final quote = Map<String, dynamic>.from(data['quote'] as Map);
          results.add({
            'category_id': id,
            'category_name': name,
            'category_code': code,
            'ride_mode': 'private',
            'passenger_count': 1,
            'quote': quote,
            'quote_status': 'quoted',
          });
          if (quote['parcel_fare'] case final num fare) {
            results.add({
              'category_id': id,
              'category_name': 'Parcel · $name',
              'category_code': code,
              'ride_mode': 'parcel',
              'passenger_count': 1,
              'quote': {
                ...quote,
                'ride_mode': 'parcel',
                'estimated_fare': fare,
              },
              'quote_status': 'quoted',
            });
          }
          if (!_parcelOnly && (code == 'auto' || code == 'autorickshaw')) {
            try {
              final sharedResponse = await QuickRideBackend.invoke(
                'ride-booking',
                body: _request(
                  'quote',
                  categoryId: id,
                  rideMode: 'shared_auto',
                  passengerCount: _passengerCount,
                ),
              );
              final sharedData = Map<String, dynamic>.from(
                sharedResponse.data as Map,
              );
              final sharedQuote = Map<String, dynamic>.from(
                sharedData['quote'] as Map,
              );
              if (sharedQuote['shared_auto'] is Map) {
                results.add({
                  'category_id': id,
                  'category_name': 'Shared Auto',
                  'category_code': code,
                  'ride_mode': 'shared_auto',
                  'passenger_count': 1,
                  'quote': sharedQuote,
                  'quote_status': 'quoted',
                });
              }
            } catch (_) {
              // Shared Auto is an optional mode; private Auto stays visible.
            }
          }
        } catch (error) {
          failures.add(name + ': unavailable');
          results.add({
            'category_id': id,
            'category_name': name,
            'category_code': code,
            'ride_mode': 'private',
            'passenger_count': 1,
            'quote': null,
            'quote_status': 'fare_unavailable',
            'error': 'unavailable',
          });
        }
      }

      for (var i = 0; i < categories.length; i += 3) {
        if (!mounted || epoch != _pointEpoch) return;
        await Future.wait(categories.skip(i).take(3).map(fetchCategory));
      }
      if (!mounted || epoch != _pointEpoch) return;
      final order = {
        for (var i = 0; i < categories.length; i++) categories[i]['id']: i,
      };
      results.sort((a, b) {
        final byCategory = order[a['category_id']]!.compareTo(
          order[b['category_id']]!,
        );
        if (byCategory != 0) return byCategory;
        const modes = ['private', 'shared_auto', 'parcel'];
        return modes
            .indexOf(a['ride_mode'])
            .compareTo(modes.indexOf(b['ride_mode']));
      });
      setState(() {
        _serviceQuotes = results
            .where(
              (item) =>
                  item['quote'] is Map &&
                  (!_parcelOnly || item['ride_mode'] == 'parcel'),
            )
            .toList();
        if (_serviceQuotes.isEmpty && failures.isNotEmpty) {
          _failedQuotes = true;
          _recovery.failed();
        }
        final selected =
            _serviceQuotes
                .where(
                  (item) =>
                      (item['category_id'] as num).toInt() == _categoryId &&
                      item['ride_mode'] == _rideMode &&
                      item['quote'] is Map,
                )
                .firstOrNull ??
            _serviceQuotes.firstOrNull;
        if (selected != null) {
          _categoryId = (selected['category_id'] as num).toInt();
          _rideMode = selected['ride_mode'].toString();
        }
        _pendingBookingKey = null;
        _quote = selected == null
            ? null
            : Map<String, dynamic>.from(selected['quote'] as Map);
        _booking = null;
        _sharedAuto = null;
        _error = _parcelOnly && _serviceQuotes.isEmpty && failures.isEmpty
            ? 'Parcel is unavailable for this pickup. Try a different pickup or choose another service.'
            : _serviceQuotes.isEmpty
            ? (failures.isEmpty
                  ? 'Vehicle types are listed, but fares are not configured yet.'
                  : 'Vehicle types are listed, but fares could not be loaded. Please try again.')
            : null;
      });
      unawaited(_noteQuote());
    });
  }

  Future<void> _noteQuote() async {
    final quote = _quote;
    if (quote == null || QuickRideAuth.currentUser == null) return;
    try {
      final count = quote['availability']?['available_count'];
      await QuickRideBackend.client.rpc('note_quote_view', params: {
        'p_pin': quote['pincode']?.toString(), 'p_vehicle': _categoryId,
        'p_metres': quote['distance_m'], 'p_fare': quote['estimated_fare'],
        'p_available': count is num ? count > 0 : null,
      }).timeout(const Duration(seconds: 4));
    } catch (_) {
      // Quotes and booking remain available when measurement fails.
    }
  }

  void _selectServiceOption(Map<String, dynamic> option) {
    setState(() {
      _categoryId = (option['category_id'] as num).toInt();
      _rideMode = option['ride_mode'].toString();
      _passengerCount = 1;
      _quote = option['quote'] is Map
          ? Map<String, dynamic>.from(option['quote'] as Map)
          : null;
      _sharedAutoCapacity =
          ((_quote?['shared_auto'] as Map?)?['max_passengers'] as num?)
              ?.toInt() ??
          3;
      _booking = null;
      _sharedAuto = null;
    });
    unawaited(_noteQuote());
  }

  String _parcelDescription = '';
  String? _pendingBookingKey;

  Future<void> _bookRide() async {
    final user = QuickRideAuth.currentUser;
    if (user == null) {
      setState(() => _error = 'Sign in before confirming your ride.');
      try {
        await QuickRideAuth.signInWithGoogle(
          redirectTo: 'in.quickride.customer://login-callback',
        );
      } catch (error) {
        if (mounted)
          setState(() => _error = 'Google sign-in failed. Please try again.');
      }
      return;
    }
    if (_rideMode == 'parcel' && _parcelDescription.trim().length < 2) {
      setState(() => _error = 'Describe the parcel before booking.');
      return;
    }
    if (_locating || _busy) return;
    final fixTime = _pickup?.fixTime;
    if (fixTime != null &&
        _pendingBookingKey == null &&
        (_gpsInvalid ||
            DateTime.now().difference(fixTime) > const Duration(minutes: 1))) {
      await _tryCurrentLocation(fresh: true);
      if (mounted && !_gpsInvalid && _error == null)
        setState(
          () => _error = 'Pickup refreshed. Review your fare before booking.',
        );
      return;
    }
    if (_quote == null) {
      setState(() => _error = 'Search again to get a fare before booking.');
      return;
    }
    if (_busy) return;
    await _run(() async {
      final key = _pendingBookingKey ??=
          DateTime.now().microsecondsSinceEpoch.toString() +
          '-' +
          Random.secure().nextInt(1 << 32).toString();
      final response = await QuickRideBackend.invoke(
        'ride-booking',
        body: {..._request('book'), 'idempotencyKey': key},
      );
      final data = Map<String, dynamic>.from(response.data as Map);
      if (!mounted) return;
      setState(() {
        _booking = Map<String, dynamic>.from(data['ride'] as Map);
        _sharedAuto = data['shared_auto'] is Map
            ? Map<String, dynamic>.from(data['shared_auto'] as Map)
            : null;
      });
    });
    final rideId = _booking?['id']?.toString();
    if (mounted && rideId != null && rideId.isNotEmpty) {
      context.push('/ride/' + Uri.encodeComponent(rideId));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    final quoteEpoch = _quotingEpoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on FunctionException catch (error) {
      final details = error.details;
      final failure = details is Map ? details['error'] : null;
      final code = failure is Map ? failure['code'] : null;
      if (mounted)
        setState(
          () => _error = switch (code) {
            'INVALID_SESSION' ||
            'AUTH_REQUIRED' => 'Sign in again before booking.',
            'BOOKING_REJECTED' =>
              'Booking could not be confirmed. Check My rides before retrying and refresh your fare.',
            'SERVICE_NOT_AVAILABLE' || 'FARE_NOT_CONFIGURED' =>
              'This service is unavailable here. Refresh the available vehicles.',
            'NO_ROUTE' || 'ROUTE_PROVIDER_ERROR' =>
              'Could not find a route. Check both locations and try again.',
            _ =>
              'Could not confirm your request. Check My rides before retrying.',
          },
        );
    } catch (error) {
      if (mounted)
        setState(
          () => _error =
              'Check your connection and My rides before trying again.',
        );
    } finally {
      if (mounted && (quoteEpoch == null || quoteEpoch == _quotingEpoch)) {
        setState(() {
          _quotingEpoch = null;
          _busy = false;
        });
      }
    }
  }

  Widget _bookingLocationChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
      elevation: 2,
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              if (icon == Icons.trip_origin_rounded)
                IconButton(
                  tooltip: 'Use current location',
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy || _locating
                      ? null
                      : () => _tryCurrentLocation(fresh: true),
                  icon: _locating
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(
                          Icons.my_location_rounded,
                          color: Color(0xFF159B65),
                          size: 20,
                        ),
                )
              else
                Icon(icon, size: 18),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const Icon(Icons.edit_outlined, size: 17),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedCategory = _categories.firstWhere(
      (item) => (item['id'] as num?)?.toInt() == _categoryId,
      orElse: () => {'name': 'Ride'},
    );
    final selectedVehicleName = _rideMode == 'parcel'
        ? 'Parcel delivery'
        : _rideMode == 'shared_auto'
        ? 'Shared Auto'
        : selectedCategory['name'].toString();
    final selectedAvailability =
        ((_quote?['availability'] as Map?)?['available_count'] as num?)
            ?.toInt() ??
        0;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go('/');
      },
      child: Scaffold(
        bottomNavigationBar: _quote == null || _editingLocation || _locating
            ? null
            : SafeArea(
                top: false,
                child: Material(
                  elevation: 12,
                  color: Theme.of(context).colorScheme.surface,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                selectedVehicleName,
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            Text(
                              '₹${(_quote!['estimated_fare'] as num).toStringAsFixed(0)}',
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: _busy ? null : _bookRide,
                            child: Text(
                              selectedAvailability > 0
                                  ? 'Book $selectedVehicleName'
                                  : 'Start searching for $selectedVehicleName',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
        body: CustomScrollView(
          slivers: [
            CollapsibleMapSliver(
              expandedHeightFactor: 0.54,
              collapsedHeightFactor: 0.20,
              child: SizedBox.expand(
                child: Stack(
                  children: [
                    QuickRideMapView(
                      key: const ValueKey('quick-ride-booking-map'),
                      initialCenter: _pickup == null
                          ? const LatLng(25.45, 81.85)
                          : LatLng(_pickup!.latitude, _pickup!.longitude),
                      initialZoom: 13.5,
                      cameraTarget: _pickup == null
                          ? null
                          : LatLng(_pickup!.latitude, _pickup!.longitude),
                      recenterSignal: _mapRecenterSignal,
                      currentPosition: _gpsInvalid || _pickup?.fixTime == null
                          ? null
                          : LatLng(_pickup!.latitude, _pickup!.longitude),
                      pickup: _pickup == null
                          ? null
                          : LatLng(_pickup!.latitude, _pickup!.longitude),
                      destination: _destination == null
                          ? null
                          : LatLng(
                              _destination!.latitude,
                              _destination!.longitude,
                            ),
                      routePoints: _quoteRoutePoints,
                      onMapCreated: (map) {
                        _mapController = map;
                        final routePoints = _quoteRoutePoints;
                        final pickup = _pickup;
                        if (routePoints.length >= 2) {
                          map.fitRoute(
                            routePoints,
                            padding: const EdgeInsets.fromLTRB(28, 70, 28, 70),
                          );
                        } else if (pickup != null) {
                          map.moveTo(
                            LatLng(pickup.latitude, pickup.longitude),
                            zoom: 15,
                          );
                        }
                      },
                      fitRouteBottomInset: 70,
                    ),
                    Positioned(
                      left: 14,
                      top: MediaQuery.paddingOf(context).top + 10,
                      child: Material(
                        color: Theme.of(context).colorScheme.surface,
                        shape: const CircleBorder(),
                        elevation: 3,
                        child: IconButton(
                          tooltip: 'Back',
                          onPressed: () => context.go('/'),
                          icon: const Icon(Icons.arrow_back_rounded),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 68,
                      right: 14,
                      top: MediaQuery.paddingOf(context).top + 10,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _bookingLocationChip(
                            icon: Icons.trip_origin_rounded,
                            label: _pickup?.address ?? 'Choose pickup',
                            onTap: () => _editLocation(true),
                          ),
                          const SizedBox(height: 6),
                          _bookingLocationChip(
                            icon: Icons.flag_rounded,
                            label:
                                _destination?.address ?? 'Choose destination',
                            onTap: () => _editLocation(false),
                          ),
                        ],
                      ),
                    ),
                    if (_loadingPreviewRoute)
                      const Positioned(
                        left: 14,
                        right: 14,
                        bottom: 12,
                        child: LinearProgressIndicator(minHeight: 2),
                      ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: ListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                children: [
                  if (_editingLocation) ...[
                    TextField(
                      controller: _locationSearch,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onChanged: _onLocationSearchChanged,
                      onSubmitted: (value) {
                        _locationSearchDebounce?.cancel();
                        _loadLocationSuggestions(value, ++_searchEpoch);
                      },
                      decoration: InputDecoration(
                        hintText: _selectPickup
                            ? 'Search pickup location'
                            : 'Search destination',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _searchingLocation
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : IconButton(
                                onPressed: () => setState(() {
                                  ++_searchEpoch;
                                  _places.cancel();
                                  _locationSearchDebounce?.cancel();
                                  _searchingLocation=false;
                                  _editingLocation = false;
                                  _locationSuggestions = const [];
                                  _locationSearch.clear();
                                }),
                                icon: const Icon(Icons.close_rounded),
                              ),
                      ),
                    ),
                    if(_locationSearch.text.trim().isEmpty)...[
                      if(_selectPickup) ListTile(leading:const Icon(Icons.my_location),
                        title:const Text('Use current location'),onTap:()=>_tryCurrentLocation(fresh:true)),
                      Wrap(spacing:8,children:[
                        for(final term in ['Hospital','Railway station','Bus station'])
                          ActionChip(label:Text(term),onPressed:(){
                            _locationSearch.text=term;
                            _onLocationSearchChanged(term);
                          }),
                      ]),
                      for(final place in [
                        ...QuickRideCustomerPreferences.recentPlaces.value.take(3),
                        ...QuickRideCustomerPreferences.savedPlaces.value.where((saved)=>!QuickRideCustomerPreferences.recentPlaces.value.any((r)=>r['latitude']==saved['latitude'] && r['longitude']==saved['longitude'])).take(3),
                      ]) ListTile(dense:true,title:Text(place['name']),subtitle:Text(place['address']),
                         onTap:()=>_chooseLocationSuggestion(QuickRideSearchResult(
                           name:place['name'],address:place['address'],placeId:place['address'],resultType:'local',
                           point:LatLng((place['latitude'] as num).toDouble(),(place['longitude'] as num).toDouble())))),
                    ],
                    if (!_searchingLocation && _locationSearch.text.trim().length>=2 && _locationSuggestions.isEmpty && _error==null)
                      const ListTile(title: Text('No matches. Try a nearby landmark, village or longer name.')),
                    if (_locationSuggestions.isNotEmpty)
                      ..._locationSuggestions.map(
                        (suggestion) => ListTile(
                          dense: true,
                          leading: const Icon(Icons.place_outlined),
                          title: Text(
                            suggestion.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            suggestion.description(QuickRideMaps.devicePoint),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: _busy
                              ? null
                              : () => _chooseLocationSuggestion(suggestion),
                        ),
                      ),
                  ],
                  if (_loadingCategories) const LinearProgressIndicator(),
                  if (!_loadingCategories && _categories.isEmpty)
                    const Text('No vehicle services are configured yet.'),
                  const SizedBox(height: 10),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  FilledButton(
                    onPressed: _busy ? null : _getQuote,
                    child: _busy
                        ? const CircularProgressIndicator()
                        : Text(
                            _serviceQuotes.isEmpty
                                ? 'Load vehicle options'
                                : _quote != null
                                ? 'Search again'
                                : 'Search for selected vehicle',
                          ),
                  ),
                  if (_serviceQuotes.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Choose your vehicle',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Only vehicles with published fares are shown. Driver availability is checked separately.',
                    ),
                    const SizedBox(height: 8),
                    ..._serviceQuotes.where((item) => item['quote'] is Map).map(
                      (option) {
                        final quoteValue = option['quote'];
                        final quote = quoteValue is Map
                            ? Map<String, dynamic>.from(quoteValue)
                            : null;
                        final isSelected =
                            _categoryId ==
                                (option['category_id'] as num).toInt() &&
                            _rideMode == option['ride_mode'];
                        final distance = (quote?['distance_m'] as num?)
                            ?.toDouble();
                        final duration = (quote?['duration_s'] as num?)
                            ?.toInt();
                        final shared = option['ride_mode'] == 'shared_auto';
                        final fareLabel = quote == null
                            ? ''
                            : '₹' +
                                  (quote['estimated_fare'] as num)
                                      .toStringAsFixed(0);
                        final detail = <String>[
                          if (distance != null && duration != null)
                            (distance / 1000).toStringAsFixed(1) +
                                ' km · ' +
                                (duration / 60).ceil().toString() +
                                ' min',
                          if (shared) 'Shared ride',
                        ].join('\n');
                        return Card(
                          color: isSelected
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                          child: ListTile(
                            leading: CircleAvatar(
                              child: Icon(
                                shared
                                    ? Icons.groups_2_outlined
                                    : option['category_code'] == 'bike'
                                    ? Icons.two_wheeler
                                    : option['category_code'] == 'auto' ||
                                          option['category_code'] ==
                                              'autorickshaw'
                                    ? Icons.electric_rickshaw
                                    : option['category_code'] == 'suv'
                                    ? Icons.airport_shuttle_outlined
                                    : Icons.local_taxi_outlined,
                              ),
                            ),
                            title: Text(option['category_name'].toString()),
                            subtitle: Text(
                              detail,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  fareLabel,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _selectServiceOption(option),
                                  child: Text(
                                    isSelected ? 'Selected' : 'Choose',
                                  ),
                                ),
                              ],
                            ),
                            onTap: _busy
                                ? null
                                : () => _selectServiceOption(option),
                          ),
                        );
                      },
                    ),
                    if (QuickRideAuth.currentUser == null)
                      FilledButton.icon(
                        onPressed: _busy ? null : _getQuote,
                        icon: const Icon(Icons.login_rounded),
                        label: const Text('Sign in to check fares'),
                      ),
                  ],
                  if (_quote != null) ...[
                    const SizedBox(height: 10),
                    if (_rideMode == 'parcel')
                      TextFormField(
                        initialValue: _parcelDescription,
                        maxLength: 160,
                        decoration: const InputDecoration(
                          labelText: 'Parcel contents and size',
                          helperText:
                              'Keep contact details and delivery codes private.',
                        ),
                        onChanged: (value) => _parcelDescription = value,
                      ),
                    if (_rideMode == 'shared_auto') ...[
                      DropdownButtonFormField<int>(
                        initialValue: _passengerCount,
                        decoration: const InputDecoration(
                          labelText: 'Shared Auto passengers',
                          helperText:
                              'Maximum 3 passengers, subject to pincode settings.',
                        ),
                        items: [1, 2, 3]
                            .where((count) => count <= _sharedAutoCapacity)
                            .map(
                              (count) => DropdownMenuItem(
                                value: count,
                                child: Text(
                                  '$count passenger${count == 1 ? '' : 's'}',
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: _busy
                            ? null
                            : (value) {
                                if (value == null) return;
                                setState(() {
                                  _passengerCount = value;
                                  _quote = null;
                                });
                                unawaited(_getQuote());
                              },
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: _busy ? null : _getQuote,
                        child: const Text('Refresh Shared Auto fare'),
                      ),
                    ],
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _rideMode == 'shared_auto'
                                  ? 'Shared Auto · $_passengerCount passenger(s)'
                                  : 'Selected ride · ${_categories.firstWhere((item) => (item['id'] as num).toInt() == _categoryId, orElse: () => {'name': 'Ride'})['name']}',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (_rideMode == 'shared_auto')
                              const Text(
                                'Your fare is separate from other passengers’ bookings.',
                              ),
                            Text(
                              '₹${(_quote!['estimated_fare'] as num).toStringAsFixed(2)}',
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                            Text(
                              '${((_quote!['distance_m'] as num) / 1000).toStringAsFixed(1)} km · ${(((_quote!['duration_s'] as num) / 60).ceil())} min',
                            ),
                            const SizedBox(height: 10),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (_booking != null) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _sharedAuto == null
                                  ? 'Ride requested'
                                  : 'Shared Auto requested',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text('Ride ID: ' + _booking!['id'].toString()),
                            if (_sharedAuto != null) ...[
                              Text(
                                'Shared Auto seats reserved: ' +
                                    (_sharedAuto!['reserved_seats'] ??
                                            _passengerCount)
                                        .toString() +
                                    ' of ' +
                                    (_sharedAuto!['seat_capacity'] ?? 3)
                                        .toString(),
                              ),
                              if (_sharedAuto!['joined_existing_trip'] == true)
                                const Text(
                                  'You joined an existing compatible Auto trip.',
                                ),
                              if (_sharedAuto!['status'] != null)
                                Text(
                                  'Shared trip status: ' +
                                      _sharedAuto!['status']
                                          .toString()
                                          .replaceAll('_', ' '),
                                ),
                            ],
                            Text('Status: ' + _booking!['status'].toString()),
                          ],
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () => context.push(
                        '/ride/' +
                            Uri.encodeComponent(_booking!['id'].toString()),
                      ),
                      icon: const Icon(Icons.my_location),
                      label: const Text('Track this ride'),
                    ),
                    _RideStatusStream(rideId: _booking!['id'].toString()),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RideStatusStream extends StatelessWidget {
  const _RideStatusStream({required this.rideId});
  final String rideId;

  @override
  Widget build(BuildContext context) {
    final user = QuickRideAuth.currentUser;
    if (user == null || !QuickRideBackend.isInitialized)
      return const SizedBox.shrink();
    final stream = QuickRideBackend.client
        .from('rides')
        .stream(primaryKey: ['id'])
        .eq('customer_id', user.id);
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: stream,
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();
        final matching = snapshot.data!.where(
          (row) => row['id'].toString() == rideId,
        );
        if (matching.isEmpty) return const SizedBox.shrink();
        final ride = matching.first;
        return Card(
          child: ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('Live ride status'),
            subtitle: Text(ride['status'].toString().replaceAll('_', ' ')),
          ),
        );
      },
    );
  }
}
