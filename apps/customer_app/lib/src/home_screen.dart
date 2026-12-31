import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import '../customer_preferences.dart';

import 'collapsible_map_sliver.dart';

class CustomerHomeScreen extends StatefulWidget {
  const CustomerHomeScreen({super.key});

  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen> {
  final _searchController = TextEditingController();
  final _speech = stt.SpeechToText();
  Timer? _searchDebounce;
  StreamSubscription<dynamic>? _authSubscription;
  late final AppLifecycleListener _lifecycle;
  bool _devicePickup = true;
  DateTime? _fixTime;
  LatLng? _currentPosition, _approximate;
  QuickRidePlace? _pickup;
  QuickRidePlace? _destination;
  List<QuickRideSearchResult> _suggestions = const [];
  QuickRideRoute? _route;
  String? _error;
  bool _loadingLocation = true;
  final _places=PlaceSearch();
  int _queryEpoch=0;
  bool _searching = false;
  bool _listening = false;
  bool _selectingPickup = false;
  bool _loadingRoute = false;
  int _mapRecenterSignal = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            _devicePickup && QuickRideMaps.devicePoint==null &&
            !_loadingLocation &&
            !_selectingPickup)
          unawaited(_detectCurrentLocation(fresh: true, silent:true));
      },
    );
    QuickRideCustomerPreferences.recentPlaces.addListener(_recentsChanged);
    _recovery = NetworkRecovery(() {
      if (!mounted) return;
      if (_failedAddress && _currentPosition != null) {
        unawaited(_resolvePickup(_currentPosition!, _pickupEpoch));
      }
      if (_failedQuery == _searchController.text)
        unawaited(_loadSuggestions(_searchController.text));
      if (_failedRoute) unawaited(_refreshRoute());
    });
    if (QuickRideBackend.isInitialized) {
      _bindActiveRides();
      _authSubscription = QuickRideAuth.authStateChanges.listen((_) {
        if (mounted && _rideStreamUser!=QuickRideAuth.currentUser?.id) setState(_bindActiveRides);
      });
    }
    // The first launch requests foreground location. If declined, users can
    // still set pickup and destination by searching or tapping the map.
    unawaited(QuickRideMaps.browsingPoint().then((point){
      if(mounted && point!=null && _pickup==null && _devicePickup) {
        setState((){_approximate=point;_mapRecenterSignal++;});
      }
    }));
    unawaited(_detectCurrentLocation());
  }

  @override
  void dispose() {
    _places.cancel();
    _searchDebounce?.cancel();
    _lifecycle.dispose();
    _authSubscription?.cancel();
    _recovery.dispose();
    QuickRideCustomerPreferences.recentPlaces.removeListener(_recentsChanged);
    _searchController.dispose();
    unawaited(_speech.cancel());
    super.dispose();
  }

  String? _rideStreamUser;
  Stream<List<Map<String, dynamic>>>? _activeRideStream;
  static const _activeStatuses = {
    'requested',
    'searching',
    'offered',
    'accepted',
    'driver_arriving',
    'arrived',
    'in_progress',
  };

  final _lastStates=<String,String>{};
  void _bindActiveRides() {
    final userId = QuickRideAuth.currentUser?.id;
    if (userId == _rideStreamUser) return;
    _lastStates.clear();
    _rideStreamUser = userId;
    _activeRideStream = userId == null
        ? null
        : QuickRideBackend.client
              .from('rides')
              .stream(primaryKey: ['id'])
              .eq('customer_id', userId)
              .order('created_at', ascending: false)
              .limit(15).map((rows){
                final ids=rows.map((r)=>r['id'].toString()).toSet();
                _lastStates.removeWhere((id,_)=>!ids.contains(id));
                for(final r in rows){
                  final id=r['id'].toString(), status=r['status'].toString();
                  final before=_lastStates[id];
                  _lastStates[id]=status;
                  if(before==null || before==status) continue;
                  final label=const {'accepted':'Ride accepted','driver_arriving':'Driver on the way','arrived':'Driver arrived','in_progress':'Ride started','completed':'Ride completed','cancelled':'Ride cancelled'}[status];
                  if(label==null || !QuickRideNotifications.advance(id,status)) continue;
                  final event=DateTime.tryParse(r['updated_at']??'');
                  if(event==null || DateTime.now().difference(event)>const Duration(minutes:2)) continue;
                  WidgetsBinding.instance.addPostFrameCallback((_){
                    if(!mounted || _lastStates[id]!=status || _rideStreamUser!=userId) return;
                    final router=GoRouter.of(context);
                    QuickRideNotifications.banner(router.routerDelegate.navigatorKey.currentState?.overlay,label,'',
                      (){if(router.routeInformationProvider.value.uri.path!='/ride/$id') router.push('/ride/$id');},ride:id);
                  });
                }
                return rows;
              });
  }

  late final NetworkRecovery _recovery;
  bool _failedAddress = false, _failedRoute = false;
  String? _failedQuery;
  int _pickupEpoch = 0, _routeEpoch = 0;
  void _recentsChanged() => setState(() {});
  void _manualPickup() {
    _clearDestination();
    _devicePickup = false;
    _currentPosition = null;
    _fixTime = null;
    ++_pickupEpoch;
    _failedAddress = _loadingLocation = false;
  }

  Future<void> _detectCurrentLocation({bool fresh = false, bool silent = false}) async {
    final epoch = ++_pickupEpoch;
    setState(() {
      if (_devicePickup && !fresh) {
        _fixTime = null;
        _pickup = null;
        _currentPosition = null;
        ++_routeEpoch;
        _route = null;
        _loadingRoute = false;
      }
      _loadingLocation = true;
      _failedAddress = false;
      if (_selectingPickup) {
        _searchDebounce?.cancel();
        _searchController.clear();
        _suggestions = const [];
        _selectingPickup = false;
        _searching = false;
      }
    });
    try {
      final position = await QuickRideMaps.currentPosition(
        forceRefresh: fresh,
        pickup: true,
      );
      if (!mounted || epoch != _pickupEpoch) return;
      final point = LatLng(position.latitude, position.longitude);
      setState(() {
        _error=null;
        _devicePickup = true;
        _fixTime = position.timestamp;
        _currentPosition = point;
        if (!silent || _pickup == null) _mapRecenterSignal++;
        _pickup = QuickRidePlace(
          point: point,
          name: 'Current location',
          address: silent ? _pickup?.address ?? 'Current location' : 'Current location',
          postalCode: null,
        );
        _error = null;
      });
      if(_searchController.text.trim().length>=2) _onSearchChanged(_searchController.text);
      unawaited(_refreshRoute());
      await _resolvePickup(point, epoch);
    } catch (error) {
      if (!mounted || epoch != _pickupEpoch) return;
      setState(() {
        _loadingLocation = false;
        if (silent && _currentPosition != null) return;
        if (_devicePickup) _currentPosition=null;
        _error = error is StateError
            ? error.message
            : 'Check GPS and location permission or search for pickup.';
      });
    }
  }

  Future<void> _resolvePickup(LatLng point, int epoch) async {
    _failedAddress = false;
    try {
      final address = await QuickRideMaps.reverseGeocode(point);
      if (!mounted || epoch != _pickupEpoch) return;
      setState(() {
        _pickup = QuickRidePlace(
          point: point,
          name: 'Current location',
          address: address,
          postalCode: RegExp(
            r'(?<![0-9])[1-9][0-9]{5}(?![0-9])',
          ).firstMatch(address)?.group(0),
        );
      });
    } catch (_) {
      if (!mounted || epoch != _pickupEpoch) return;
      _failedAddress = true;
      _recovery.failed();
    } finally {
      if (mounted && epoch == _pickupEpoch)
        setState(() => _loadingLocation = false);
    }
  }

  void _onSearchChanged(String value) {
    if (!_selectingPickup && _destination != null) setState(_clearDestination);
    _failedQuery = null;
    _searchDebounce?.cancel();
    ++_queryEpoch;
    _places.cancel();
    setState((){
      _suggestions=QuickRideMaps.directory(value,_pickup?.point??QuickRideMaps.devicePoint??_approximate);
      _searching=value.trim().isNotEmpty;
      _error=null;
    });
    if (value.trim().isEmpty) {
      setState(() => _suggestions = const []);
      return;
    }
    _searchDebounce = Timer(
      Duration(milliseconds: value.trim().length == 1 ? 450 : 320),
      () => _loadSuggestions(value),
    );
  }

  Future<void> _loadSuggestions(String query) async {
    final epoch=++_queryEpoch;
    _failedQuery = null;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final results = await QuickRideMaps.searchSuggestions(
        query: query,
        session:_places, proximity: _devicePickup?QuickRideMaps.devicePoint??_approximate:_pickup?.point,
      );
      if (!mounted || epoch!=_queryEpoch || query != _searchController.text) return;
      final term=QuickRideMaps.normalizeQuery(query).replaceAll(' ','');
      final local=<QuickRideSearchResult>[];
      for(final e in [...QuickRideCustomerPreferences.savedPlaces.value,...QuickRideCustomerPreferences.recentPlaces.value]){
        final address=e['address'].toString();
        if(!QuickRideMaps.normalizeQuery("${e['name']} $address").replaceAll(' ','').contains(term)) continue;
        if(local.any((r)=>r.address==address)) continue;
        local.add(QuickRideSearchResult(name:e['name'],address:address,placeId:address,resultType:'local',
          point:LatLng((e['latitude'] as num).toDouble(),(e['longitude'] as num).toDouble())));
      }
      setState(() => _suggestions = [...local,...results.where((r)=>!local.any((l)=>l.address==r.address))]);
    } catch (error) {
      if (!mounted || epoch!=_queryEpoch || query != _searchController.text) return;
      _failedQuery = query;
      _recovery.failed();
      setState(
        () => _error = 'Search is temporarily unavailable. Please try again.',
      );
    } finally {
      if (mounted && epoch==_queryEpoch) setState(() => _searching = false);
    }
  }

  Future<void> _chooseSuggestion(QuickRideSearchResult suggestion) async {
    _searchDebounce?.cancel();
    ++_queryEpoch;
    _places.cancel();
    final wasSelectingPickup = _selectingPickup;
    final epoch = _pickupEpoch;
    _failedQuery = null;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final place = await QuickRideMaps.retrieveSuggestion(suggestion);
      if (!mounted || (wasSelectingPickup && epoch != _pickupEpoch)) return;
      setState(() {
        if (wasSelectingPickup) {
          _manualPickup();
          _pickup = place;
          _mapRecenterSignal += 1;
          _selectingPickup = false;
        } else {
          _destination = place;
        }
        _searchController.clear();
        _suggestions = const [];
        _searching = false;
      });
      if(suggestion.resultType!='google')await QuickRideCustomerPreferences.addRecentPlace({
        'name': place.name,
        'address': place.address,
        'latitude': place.point.latitude,
        'longitude': place.point.longitude,
        'postalCode': place.postalCode,
      });
      if (mounted) setState(() {});
      await _refreshRoute();
      if (_destination != place && !wasSelectingPickup) return;
      if (!wasSelectingPickup &&
          _pickup != null &&
          _destination != null &&
          mounted) {
        _openBooking();
      }
    } catch (error) {
      if (mounted)
        setState(() {
          _searching = false;
          _error = 'Could not select that location. Please search again.';
        });
    }
  }

  Future<void> _refreshRoute() async {
    final epoch = ++_routeEpoch;
    _failedRoute = false;
    _route = null;
    final origin = _pickup?.point;
    final destination = _destination?.point;
    if (origin == null || destination == null) {
      if (mounted) setState(() => _route = null);
      return;
    }
    setState(() => _loadingRoute = true);
    try {
      final route = await QuickRideMaps.drivingRoute(
        origin: origin,
        destination: destination,
      );
      if (!mounted || epoch != _routeEpoch) return;
      setState(() {
        _route = route;
        _error = null;
      });
    } catch (error) {
      if (!mounted || epoch != _routeEpoch) return;
      _failedRoute = true;
      _recovery.failed();
      setState(() {
        _route = null;
        _error =
            'Route preview is temporarily unavailable. You can still continue to fare search.';
      });
    } finally {
      if (mounted && epoch == _routeEpoch)
        setState(() => _loadingRoute = false);
    }
  }

  Future<void> _toggleMicrophone() async {
    if (_speech.isListening) {
      await _speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }
    final ready = await _speech.initialize(
      onStatus: (status) {
        if (mounted) setState(() => _listening = status == 'listening');
      },
      onError: (error) {
        if (mounted) {
          setState(() {
            _listening = false;
            _error =
                'Voice search is unavailable. You can type your destination instead.';
          });
        }
      },
    );
    if (!ready) {
      if (mounted) {
        setState(
          () => _error =
              'Microphone permission or speech recognition is unavailable.',
        );
      }
      return;
    }
    setState(() => _listening = true);
    await _speech.listen(
      listenOptions: stt.SpeechListenOptions(
        localeId: QuickRideCustomerPreferences.locale.value.languageCode == 'hi'
            ? 'hi_IN'
            : 'en_IN',
        listenFor: const Duration(seconds: 45),
        pauseFor: const Duration(seconds: 4),
      ),
      onResult: (result) {
        _searchController.text = result.recognizedWords;
        _searchController.selection = TextSelection.collapsed(
          offset: _searchController.text.length,
        );
        if (result.finalResult) {
          _onSearchChanged(result.recognizedWords);
        }
        if (mounted) setState(() {});
      },
    );
  }

  void _openBooking() {
    final pickup = _pickup;
    final destination = _destination;
    if (pickup == null || destination == null) {
      setState(
        () => _error = 'Select both pickup and destination to continue.',
      );
      return;
    }
    final pushed = context.push(
      '/book',
      extra: {
        'pickup': {
          'fixTime': _fixTime,
          'longitude': pickup.point.longitude,
          'latitude': pickup.point.latitude,
          'address': pickup.address,
          'pincode': pickup.postalCode,
        },
        'destination': {
          'longitude': destination.point.longitude,
          'latitude': destination.point.latitude,
          'address': destination.address,
        },
      },
    );
    setState(_clearDestination);
    pushed.then((_) {
      if (mounted &&
          _devicePickup &&
          !_loadingLocation &&
          _destination == null &&
          ModalRoute.of(context)?.isCurrent == true)
        unawaited(_detectCurrentLocation(fresh: true, silent:true));
    });
  }

  void _clearDestination() {
    ++_routeEpoch;
    _destination = null;
    _route = null;
    _failedRoute = false;
    _loadingRoute = false;
    _mapRecenterSignal++;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final pickupLabel =
        _pickup?.address ??
        (_loadingLocation
            ? 'Detecting your location…'
            : 'Choose pickup location');

    final map = Stack(
      fit: StackFit.expand,
      children: [
        QuickRideMapView(
          initialCenter:
              _pickup?.point ?? _currentPosition ?? _approximate ?? const LatLng(22.5, 79.0),
          initialZoom: _pickup==null && _currentPosition==null && _approximate==null?4:13.5,
          onTap:(point) async {
            final pickup=_selectingPickup || _pickup==null;
            final ok=await showDialog<bool>(context:context,builder:(dialog)=>AlertDialog(
              title:Text(pickup?'Use this pickup?':'Use this destination?'),
              content:Text('${point.latitude.toStringAsFixed(6)}, ${point.longitude.toStringAsFixed(6)}'),
              actions:[
                TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const Text('Cancel')),
                FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const Text('Use pin')),
              ]));
            if(ok!=true || !mounted) return;
            _selectingPickup=pickup;
            await _chooseSuggestion(QuickRideSearchResult(name:'Dropped pin',address:'${point.latitude}, ${point.longitude}',
              point:point,placeId:'pin:${point.latitude},${point.longitude}',resultType:'pin'));
          },
          currentPosition: _currentPosition,
          cameraTarget: _pickup?.point ?? _currentPosition ?? _approximate,
          pickup: _pickup?.point,
          destination: _destination?.point,
          routePoints: _route?.points ?? const [],
          followCurrentPosition: false,
          recenterSignal: _mapRecenterSignal,
          fitRouteBottomInset: 110,
        ),
        Positioned(bottom:26,left:12,child:LocationRecovery(retry:(){
          if(_devicePickup && !_selectingPickup && !_loadingLocation) unawaited(_detectCurrentLocation(fresh:true));
        })),
        if (_approximate!=null && _pickup==null)
          const Positioned(top:12,left:12,child:Chip(label:Text('Last known area · confirm pickup'))),
        if (_loadingRoute)
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: LinearProgressIndicator(minHeight: 2),
          ),
      ],
    );

    final bookingCard = Card(
      elevation: 1,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
        child: Column(
          children: [
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: IconButton(
                tooltip: 'Use current location',
                onPressed: _loadingLocation
                    ? null
                    : () => _detectCurrentLocation(fresh: true),
                icon: const Icon(
                  Icons.my_location_rounded,
                  color: Color(0xFF159B65),
                ),
              ),
              title: const Text(
                'Pickup',
                style: TextStyle(fontSize: 11, letterSpacing: 0.8),
              ),
              subtitle: Text(
                pickupLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              trailing: IconButton(
                tooltip: 'Edit pickup',
                onPressed: () => setState(() {
                  _selectingPickup = true;
                  _searchController.clear();
                  _suggestions = const [];
                  _error = null;
                }),
                icon: const Icon(Icons.edit_location_alt_outlined),
              ),
            ),
            const Divider(height: 1),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onChanged: _onSearchChanged,
                    onSubmitted: _loadSuggestions,
                    decoration: InputDecoration(
                      hintText: _selectingPickup
                          ? 'Search pickup location'
                          : 'Enter destination',
                      prefixIcon: const Icon(Icons.search_rounded),
                      isDense: true,
                      filled: true,
                      fillColor: colors.surfaceContainerHighest,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: _listening ? 'Stop voice search' : 'Search by voice',
                  onPressed: _toggleMicrophone,
                  icon: Icon(
                    _listening ? Icons.mic_rounded : Icons.mic_none_rounded,
                  ),
                ),
              ],
            ),
            if (_searching) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(minHeight: 2),
            ],
            if(!_searching && _suggestions.isEmpty && _searchController.text.trim().length>=2 && _error==null) const Text('No matches. Try a nearby landmark, village or coordinates.'),
            if (_suggestions.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 210),
                child: ListView.separated(
                  shrinkWrap: true,

                  itemCount: _suggestions.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final result = _suggestions[index];
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.place_outlined),
                      title: Text(
                        result.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        result.description(_currentPosition),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _chooseSuggestion(result),
                    );
                  },
                ),
              ),
            if (_listening)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Listening… speak your location'),
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(_error!, style: TextStyle(color: colors.error)),
              ),
            ],
          ],
        ),
      ),
    );

    final recentPlaces = QuickRideCustomerPreferences.recentPlaces.value;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          CollapsibleMapSliver(
            child: map,
            expandedHeightFactor: 0.336,
            collapsedHeightFactor: 0.20,
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (_activeRideStream != null)
                  StreamBuilder(
                    stream: _activeRideStream,
                    builder: (context, snapshot) {
                      final active = (snapshot.data ?? [])
                          .where(
                            (ride) => _activeStatuses.contains(ride['status']),
                          )
                          .firstOrNull;
                      if (active == null) return const SizedBox.shrink();
                      return Card(
                        child: ListTile(
                          leading: const Icon(Icons.route_outlined),
                          title: const Text('Track your ride'),
                          subtitle: Text(
                            active['status'].toString().replaceAll('_', ' '),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push(
                            '/ride/${Uri.encodeComponent(active['id'].toString())}',
                          ),
                        ),
                      );
                    },
                  ),
                bookingCard,
                if(_searchController.text.isEmpty && _currentPosition!=null)
                  Wrap(spacing:8,children:[
                    for(final term in ['Hospital','Railway station','Bus station'])
                      ActionChip(label:Text(term), onPressed:(){
                        _searchController.text=term;
                        _onSearchChanged(term);
                      }),
                  ]),
                if(_searchController.text.isEmpty && recentPlaces.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Recent places',
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  ...recentPlaces.map((place) {
                    final title = place['name']?.toString() ?? 'Recent place';
                    final address = place['address']?.toString() ?? '';
                    final latitude = (place['latitude'] as num).toDouble();
                    final longitude = (place['longitude'] as num).toDouble();
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.history_rounded),
                      title: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: ValueListenableBuilder<List<Map<String, dynamic>>>(
                        valueListenable:
                            QuickRideCustomerPreferences.savedPlaces,
                        builder: (context, savedPlaces, _) {
                          final isFavourite = savedPlaces.any(
                            (saved) =>
                                saved['is_favorite'] == true &&
                                (saved['latitude'] as num?)?.toDouble() ==
                                    latitude &&
                                (saved['longitude'] as num?)?.toDouble() ==
                                    longitude,
                          );
                          return IconButton(
                            tooltip: isFavourite
                                ? 'Remove from favourites'
                                : 'Add to favourites',
                            icon: Icon(
                              isFavourite
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              color: isFavourite
                                  ? const Color(0xFFE45872)
                                  : null,
                            ),
                            onPressed: () async {
                              if (isFavourite) {
                                await QuickRideCustomerPreferences.removeSavedPlace(
                                  place,
                                );
                              } else {
                                await QuickRideCustomerPreferences.addSavedPlace(
                                  {...place, 'is_favorite': true},
                                );
                              }
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      isFavourite
                                          ? 'Removed from favourites'
                                          : 'Added to favourites',
                                    ),
                                    duration: const Duration(seconds: 1),
                                  ),
                                );
                              }
                            },
                          );
                        },
                      ),
                      onTap: () {
                        unawaited(
                          QuickRideCustomerPreferences.addRecentPlace(place),
                        );
                        final selected = QuickRidePlace(
                          point: LatLng(latitude, longitude),
                          name: title,
                          address: address,
                          postalCode: place['postalCode']?.toString(),
                        );
                        _searchDebounce?.cancel();
    ++_queryEpoch;
    _places.cancel();
    final wasSelectingPickup = _selectingPickup;
                        setState(() {
                          if (wasSelectingPickup) {
                            _manualPickup();
                            _pickup = selected;
                            _mapRecenterSignal += 1;
                            _selectingPickup = false;
                          } else {
                            _destination = selected;
                          }
                        });
                        unawaited(() async {
                          await _refreshRoute();
                          if (!wasSelectingPickup &&
                              _destination == selected &&
                              _pickup != null &&
                              _destination != null &&
                              mounted) {
                            _openBooking();
                          }
                        }());
                      },
                    );
                  }),
                ],
                if(_searchController.text.isEmpty && QuickRideCustomerPreferences.savedPlaces.value.isNotEmpty)...[
                  const Text('Saved places'),
                  for(final entry in QuickRideCustomerPreferences.savedPlaces.value.where((e)=>!recentPlaces.any((r)=>r['latitude']==e['latitude'] && r['longitude']==e['longitude'])).take(3))
                    ListTile(leading:const Icon(Icons.bookmark_outline),title:Text(entry['name']),subtitle:Text(entry['address']),
                      onTap:()=>_chooseSuggestion(QuickRideSearchResult(placeId:entry['address'],point:LatLng((entry['latitude'] as num).toDouble(),(entry['longitude'] as num).toDouble()),name:entry['name'],address:entry['address'],resultType:'saved'))),
                ],
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
