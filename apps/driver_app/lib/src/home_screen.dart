import 'offer_tones.dart';
import 'location_notice.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'driver_strings.dart';
import 'driver_location.dart';
import 'pickup_distance.dart';
import 'dart:async';
import 'dart:math';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import 'driver_bottom_navigation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

class DriverHomeScreen extends StatefulWidget {
  const DriverHomeScreen({super.key, this.suppressAutoRestore = false});
  final bool suppressAutoRestore;
  @override
  State<DriverHomeScreen> createState() => _DriverHomeScreenState();
}

class _DriverHomeScreenState extends State<DriverHomeScreen> {
  final _registration = TextEditingController();
  final _make = TextEditingController();
  final _model = TextEditingController();
  final _color = TextEditingController();
  final _otp = TextEditingController();
  bool _busy = false;
  bool _online = false;
  bool _changingAvailability = false;
  LatLng? _currentPosition;
  int _mapRecenterSignal = 0;
  bool _syncingAvailability = false;
  String? _availabilitySyncKey;
  List<Map<String, dynamic>> _categories = [];
  int? _categoryId;
  StreamSubscription<dynamic>? _locationSubscription;
  StreamSubscription<dynamic>? _authSubscription;

  String? _message;
  Future<bool>? _isNew;
  Map<String, dynamic>? _verifiedProfile;
  Timer? _retryTimer;
  int _retries = 0;
  void _scheduleRetry() {
    if (_retryTimer != null) return;
    _retryTimer = Timer(Duration(seconds: _retries >= 5 ? 30 : 1 << _retries++), () {
      _retryTimer = null;
      if (mounted && QuickRideAuth.currentUser != null) _retryProfile();
    });
  }

  bool _onTrip = false;

  void _retryProfile() {
    setState(() {
      _isNew = null;
      _streamUser = null;
    });
  }

  Widget _profileError() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Unable to verify your driver profile.'),
        FilledButton(onPressed: _retryProfile, child: const Text('Retry')),
      ],
    ),
  );
  List<Map<String, dynamic>> _documents = [];
  bool _loadingDocuments = false;
  String? _uploadingDocumentType;
  final Map<String, DateTime?> _documentExpiryDates = {};
  String? _session;

  final Map<String, Future<Map<String, dynamic>>> _offerDetailsCache = {};
  final List<Map<String, dynamic>> _polledOffers = [];

  bool _offerPollReady = false;
  Timer? _offerPollTimer;
  Timer? _idleWarning;
  String? _idleKey;
  bool _offerRealtimeFailed = false;
  bool _offerRefreshInFlight = false;
  String? _streamUser;
  late Stream<List<Map<String, dynamic>>> _profileStream;
  late Stream<List<Map<String, dynamic>>> _offerStream;
  late Stream<List<Map<String, dynamic>>> _chainOfferStream;
  late Stream<List<Map<String, dynamic>>> _ridesStream;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _session=QuickRideBackend.isInitialized?QuickRideAuth.currentUser?.id:null;
    unawaited(_detectCurrentPosition());
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_retries > 0) _retryProfile();
        unawaited(_pollPendingOffers());
        if (_online && _locationSubscription == null) _startLocationUpdates();
        if(_locationSubscription==null) unawaited(_detectCurrentPosition(silent:true));
      },
    );
    _offerPollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_online &&
          _offerRealtimeFailed &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_pollPendingOffers());
      }
    });
    if (QuickRideAuth.currentUser != null) unawaited(_pollPendingOffers());

    if (QuickRideBackend.isInitialized) {
      _authSubscription = QuickRideAuth.authStateChanges.listen((_) {
        if (!mounted || _session==QuickRideAuth.currentUser?.id) return;
        _session=QuickRideAuth.currentUser?.id;
        setState(() {});
        if (QuickRideAuth.currentUser == null) {
          _locationSubscription?.cancel();
          _locationSubscription = null;
          _online = false;
          _documents = [];
          _polledOffers.clear();
          _offerPollReady = false;
          _offerRealtimeFailed = false;
          _streamUser = null;
          _availabilitySyncKey = null;
          _idleWarning?.cancel();
          _idleKey = null;
          _restoredRideId = null;
          QuickRideNotifications.shownOffers.clear();
          QuickRideNotifications.visibleDriverRides.clear();
          _verifiedProfile = null;
          unawaited(OfferTones.stop());
          _offerDetailsCache.clear();
        } else {
          _loadCategories();
          _loadDocuments();
          unawaited(_pollPendingOffers());
          unawaited(_restoreActiveDriverRide());
        }
      });
      _loadCategories();
      if (QuickRideAuth.currentUser != null) {
        unawaited(_restoreActiveDriverRide());
      }
      if (QuickRideAuth.currentUser != null) _loadDocuments();
    }
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    QuickRideNotifications.visibleDriverRides.clear();
    QuickRideNotifications.shownOffers.clear();
    _registration.dispose();
    _make.dispose();
    _model.dispose();
    _color.dispose();
    _otp.dispose();
    _locationSubscription?.cancel();
    _authSubscription?.cancel();
    _idleWarning?.cancel();
    _offerPollTimer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _pollPendingOffers() async {
    final user = QuickRideAuth.currentUser;
    if (user == null ||
        !QuickRideBackend.isInitialized ||
        _offerRefreshInFlight)
      return;
    _offerRefreshInFlight = true;
    try {
      final rows = await QuickRideBackend.client
          .from('ride_offers')
          .select()
          .eq('driver_id', user.id)
          .eq('status', 'pending')
          .gt('expires_at', DateTime.now().toUtc().toIso8601String())
          .order('offered_at', ascending: false)
          .limit(20);
      if (!mounted || QuickRideAuth.currentUser?.id != user.id) return;
      final fresh = rows.map((row) => Map<String, dynamic>.from(row)).toList();
      if (_online) {
        for (final row in fresh) {
          unawaited(OfferTones.alert(row['id'].toString(),row['expires_at']));
        }
      }
      setState(() {
        _polledOffers
          ..clear()
          ..addAll(fresh);
        _offerPollReady = true;
      });
    } catch (error) {
      debugPrint('Pending ride-offer refresh failed (${error.runtimeType}).');
    } finally {
      _offerRefreshInFlight = false;
    }
  }

  bool _restoringActiveRide = false;
  String? _restoredRideId;

  Future<void> _restoreActiveDriverRide() async {
    if (widget.suppressAutoRestore ||
        _restoringActiveRide ||
        !QuickRideBackend.isInitialized)
      return;
    final user = QuickRideAuth.currentUser;
    if (user == null) return;
    _restoringActiveRide = true;
    try {
      final ride = await QuickRideBackend.client
          .from('rides')
          .select('id,status,accepted_at,created_at')
          .eq('driver_id', user.id)
          .inFilter('status', [
            'accepted',
            'driver_arriving',
            'arrived',
            'in_progress',
          ])
          .order('accepted_at', ascending: false)
          .limit(1)
          .maybeSingle();
      final rideId = ride?['id']?.toString();
      if (!mounted ||
          rideId == null ||
          rideId.isEmpty ||
          rideId == _restoredRideId)
        return;
      _restoredRideId = rideId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.go('/ride/' + Uri.encodeComponent(rideId) + '/navigation');
      });
    } catch (error) {
      // The live ride card remains available if navigation restoration fails.
      debugPrint(
        'Active driver ride could not be restored (' +
            error.runtimeType.toString() +
            ').',
      );
    } finally {
      _restoringActiveRide = false;
    }
  }

  Future<void> _loadCategories() async {
    try {
      final rows = await QuickRideBackend.client
          .from('vehicle_categories')
          .select('id,code,name')
          .eq('is_active', true)
          .order('id');
      if (!mounted) return;
      setState(() {
        _categories = rows;
        _categoryId = rows.isEmpty ? null : (rows.first['id'] as num).toInt();
      });
    } catch (error) {
      if (mounted)
        setState(
          () => _message =
              'Vehicle options are temporarily unavailable. Please try again.',
        );
    }
  }

  Future<Map<String, dynamic>> _invoke(
    String action, [
    Map<String, dynamic> values = const {},
  ]) async {
    final response = await QuickRideBackend.invoke(
      'driver-ride-actions',
      body: {'action': action, ...values},
    );
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await work();
    } catch (error) {
      if (mounted) {
        if (error is FunctionException &&
            error.details is Map &&
            error.details['error'] is Map) {
          final cause = error.details['error'];
          if(cause['code']=='RIDE_TRANSITION_FAILED' && cause['message'].toString().contains('Refresh the ride')){
            setState(()=>_message='The ride status has changed. Review the latest details before cancelling.');
            unawaited(_restoreActiveDriverRide());
            return;
          }
          if (cause['code'] == 'OFFER_NOT_ACCEPTED') {
            setState(
              () => _message = 'Ride already assigned or no longer available.',
            );
            unawaited(_pollPendingOffers());
            return;
          }
          if (cause['code'] == 'RIDE_COMPLETION_FAILED' &&
              cause['message'].toString().contains('GPS')) {
            setState(
              () => _message =
                  'Unable to confirm the journey. Check GPS and retry or contact support.',
            );
            return;
          }
        }
        final details = error
            .toString()
            .replaceFirst('Exception: ', '')
            .replaceFirst('StateError: ', '');
        debugPrint('Driver action failed: ${error.runtimeType}');
        final friendlyMessage =
            details.contains('OTP_INVALID') ||
                details.toLowerCase().contains('wrong pickup pin')
            ? 'Wrong PIN. Please check the customer PIN and try again.'
            : (details.contains('OTP_RATE_LIMIT')
                  ? 'Too many incorrect PIN attempts. Please contact support.'
                  : 'The requested action could not be completed. Please try again.');
        setState(() => _message = friendlyMessage);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    if (_categoryId == null ||
        _registration.text.trim().isEmpty ||
        _make.text.trim().isEmpty ||
        _model.text.trim().isEmpty) {
      setState(() => _message = 'Complete the vehicle details first.');
      return;
    }
    await _run(() async {
      await _invoke('apply_driver', {
        'vehicleCategoryId': _categoryId,
        'vehicleRegistration': _registration.text.trim(),
        'vehicleMake': _make.text.trim(),
        'vehicleModel': _model.text.trim(),
        'vehicleColor': _color.text.trim(),
      });
      await _loadDocuments();
      if (mounted) {
        setState(
          () => _message =
              'Application submitted. Admin review is required before you can go online. Your service area will be detected automatically using GPS.',
        );
      }
    });
  }

  Future<void> _loadDocuments() async {
    if (!QuickRideBackend.isInitialized || QuickRideAuth.currentUser == null)
      return;
    if (mounted) setState(() => _loadingDocuments = true);
    try {
      final result = await _invoke('list_documents');
      final rows = (result['documents'] as List<dynamic>? ?? [])
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
      if (mounted) setState(() => _documents = rows);
    } catch (error) {
      if (mounted)
        setState(
          () => _message =
              'Document status could not be loaded. Please try again.',
        );
    } finally {
      if (mounted) setState(() => _loadingDocuments = false);
    }
  }

  Future<void> _uploadDocument(String documentType) async {
    final user = QuickRideAuth.currentUser;
    if (user == null) {
      setState(() => _message = 'Sign in before uploading driver documents.');
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
      );
      if (file == null) return;
      final fileLength = file.lengthSync() ?? await file.length();
      if (fileLength == null || fileLength < 1) {
        throw StateError(
          'The selected file could not be read. Please choose it again.',
        );
      }
      if (fileLength > 5 * 1024 * 1024) {
        throw StateError('Each document must be 5 MB or smaller.');
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        throw StateError('The selected file is empty. Please choose it again.');
      }
      final extension = (file.extension ?? '').toLowerCase();
      final contentType = switch (extension) {
        'pdf' => 'application/pdf',
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        _ => '',
      };
      if (contentType.isEmpty)
        throw StateError('Choose a PDF, JPG or PNG file.');
      final safeName = file.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final suffix = Random.secure().nextInt(1 << 32).toRadixString(16);
      final objectPath =
          user.id +
          '/' +
          documentType +
          '/' +
          DateTime.now().millisecondsSinceEpoch.toString() +
          '_' +
          suffix +
          '_' +
          safeName;

      setState(() {
        _uploadingDocumentType = documentType;
        _message = null;
      });
      await QuickRideBackend.client.storage
          .from('driver-documents')
          .uploadBinary(
            objectPath,
            bytes,
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );
      await _invoke('register_document', {
        'documentType': documentType,
        'objectPath': objectPath,
        'contentType': contentType,
        'byteSize': bytes.length,
        'expiresAt':
            (_documentExpiryDates[documentType] ??
                    _existingDocumentExpiry(documentType))
                ?.toIso8601String(),
      });
      await _loadDocuments();
      if (mounted) {
        setState(
          () => _message = 'Document uploaded. It is waiting for Admin review.',
        );
      }
    } catch (error) {
      if (mounted)
        setState(() => _message = 'Document upload failed. Please try again.');
    } finally {
      if (mounted) setState(() => _uploadingDocumentType = null);
    }
  }

  DateTime? _existingDocumentExpiry(String documentType) {
    final matches = _documents.where(
      (document) => document['document_type'] == documentType,
    );
    if (matches.isEmpty || matches.first['expires_at'] == null) return null;
    return DateTime.tryParse(matches.first['expires_at'].toString());
  }

  String _formatDocumentDate(DateTime value) {
    final year = value.year.toString().padLeft(4, '0');
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return year + '-' + month + '-' + day;
  }

  Future<void> _chooseDocumentExpiry(String documentType) async {
    final now = DateTime.now();
    final initial =
        _documentExpiryDates[documentType] ??
        _existingDocumentExpiry(documentType) ??
        now.add(const Duration(days: 365));
    final selected = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(now) ? now : initial,
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 30),
      helpText: 'Select document expiry date',
    );
    if (selected != null && mounted) {
      setState(() => _documentExpiryDates[documentType] = selected);
    }
  }

  Widget _documentsPanel() {
    const requiredDocuments = <String, String>{
      'driving_license': 'Driving licence',
      'vehicle_rc': 'Vehicle registration certificate',
      'insurance': 'Vehicle insurance',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Required verification documents',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 5),
            const Text(
              'Upload a clear PDF, JPG or PNG for each item. Maximum 5 MB per file. Add the expiry date where the document has one. Admin approval is required before you can go online.',
            ),
            if (_loadingDocuments) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            ...requiredDocuments.entries.map((entry) {
              final matches = _documents
                  .where((document) => document['document_type'] == entry.key)
                  .toList();
              final latest = matches.isEmpty ? null : matches.first;
              final status =
                  latest?['verification_status']?.toString() ?? 'not_uploaded';
              final existingExpiry = _existingDocumentExpiry(entry.key);
              final selectedExpiry =
                  _documentExpiryDates[entry.key] ?? existingExpiry;
              final isExpired =
                  existingExpiry != null &&
                  DateUtils.dateOnly(
                    existingExpiry,
                  ).isBefore(DateUtils.dateOnly(DateTime.now()));
              final isApproved = status == 'approved' && !isExpired;
              final isUploading = _uploadingDocumentType == entry.key;
              final statusLabel = isExpired
                  ? 'Expired'
                  : status == 'not_uploaded'
                  ? 'Not uploaded'
                  : status.replaceAll('_', ' ');
              final expiryLabel = selectedExpiry == null
                  ? 'Expiry date optional'
                  : 'Expires: ' + _formatDocumentDate(selectedExpiry);
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  isApproved
                      ? Icons.verified_rounded
                      : Icons.description_outlined,
                  color: isApproved ? Colors.green : null,
                ),
                title: Text(entry.value),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(statusLabel),
                    Text(expiryLabel),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _busy || _uploadingDocumentType != null
                          ? null
                          : () => _chooseDocumentExpiry(entry.key),
                      icon: const Icon(Icons.calendar_month_outlined, size: 16),
                      label: Text(
                        selectedExpiry == null
                            ? 'Set expiry date'
                            : 'Change expiry date',
                      ),
                    ),
                  ],
                ),
                trailing: isUploading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : isApproved
                    ? const Icon(Icons.check_circle, color: Colors.green)
                    : OutlinedButton(
                        onPressed: _busy || _uploadingDocumentType != null
                            ? null
                            : () => _uploadDocument(entry.key),
                        child: Text(
                          status == 'not_uploaded' ? 'Upload' : 'Replace',
                        ),
                      ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _setOnline(bool online) async {
    final uid = _session;
    if (_busy || _changingAvailability || _online == online || uid == null) return;
    setState(() {
      _changingAvailability = true;
      _message = null;
    });
    try {
      final fix = <String, dynamic>{};
      if (online) {
        if(!await LocationNotice.allow(context,interactive:true))return;
        final position = await QuickRideMaps.currentPosition(forceRefresh: true);
        if (!mounted || uid != _session) return;
        setState(() {
          _showPosition(LatLng(position.latitude, position.longitude));
          _mapRecenterSignal++;
        });
        fix.addAll({
          'longitude': position.longitude,
          'latitude': position.latitude,
          'accuracyM': position.accuracy,
        });
      }
      final result = await _invoke(online ? 'set_online' : 'set_offline', fix)
          .timeout(const Duration(seconds: 16));
      if (!mounted || uid != _session) return;
      final accepted = online ? (result['availability']?['online']) : false;
      if (accepted is! bool) throw StateError('Missing availability');
      setState(() {
        _online = accepted;
        _message = accepted ? 'You are online and ready to receive rides.'
            : online ? 'Service is unavailable at your current location.' : 'You are offline.';
      });
      if(!accepted)unawaited(OfferTones.stop());
      if (accepted) {
        _startLocationUpdates();
        unawaited(_pollPendingOffers());
      } else {
        await _locationSubscription?.cancel();
        _locationSubscription = null;
        if (mounted && uid == _session) unawaited(_detectCurrentPosition());
      }
    } catch (error) {
      debugPrint('Driver availability failed: ${error.runtimeType}');
      if (mounted && uid == _session) {
        setState(() => _message = online
            ? 'Unable to go online. Check GPS and your connection, then retry.'
            : 'Unable to confirm offline status. Check your connection and retry.');
        // A timeout may follow a successful commit. Re-read before retrying.
        _availabilitySyncKey = null;
        _retryProfile();
      }
    } finally {
      if (mounted) setState(() => _changingAvailability = false);
    }
  }

  Future<void> _syncAvailabilityFromProfile(Map<String, dynamic> driver) async {
    if (_changingAvailability) return;
    final status = driver['availability_status']?.toString() ?? 'offline';
    final pincodeId = driver['active_pincode_id'];
    final manual = DateTime.tryParse(driver['last_manual_activity'].toString());
    final idleKey = '$status|$manual';
    if (_idleKey != idleKey) {
      _idleKey = idleKey;
      _idleWarning?.cancel();
      if (status == 'online' && manual != null) {
        final warning = manual
            .add(const Duration(minutes: 55))
            .difference(DateTime.now());
        _idleWarning = Timer(warning, () {
          if (!mounted || !_online || _idleKey != idleKey) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('You’ll go offline soon due to inactivity.'),
              action: SnackBarAction(
                label: 'Stay online',
                onPressed: () async {
                  try {
                    await QuickRideBackend.client.rpc(
                      'record_driver_interaction',
                    );
                  } catch (_) {
                    if (mounted)
                      setState(
                        () => _message =
                            'Could not extend availability. Check your connection.',
                      );
                  }
                },
              ),
              duration: const Duration(minutes: 1),
            ),
          );
        });
      }
    }
    final shouldShareLocation = status == 'online' || status == 'busy';
    final key = '$status|$pincodeId';
    if (_syncingAvailability || _availabilitySyncKey == key) return;
    _syncingAvailability = true;
    _availabilitySyncKey = key;
    try {
      if (shouldShareLocation && pincodeId != null) {
        final trip = status == 'busy';
        if (_onTrip != trip) {
          _onTrip = trip;
          await _locationSubscription?.cancel();
          _locationSubscription = null;
          if (!mounted || _streamUser != driver['user_id']) return;
        }
        if (!_online) setState(() => _online = true);
        _startLocationUpdates();
      } else {
        if (_online) { unawaited(OfferTones.stop()); setState(() => _online = false); }
        await _locationSubscription?.cancel();
        _locationSubscription = null;
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _message =
              'Driver availability could not be restored. Please try again.',
        );
      }
      _availabilitySyncKey = null;
    } finally {
      _syncingAvailability = false;
    }
  }

  LatLng? _labelPoint;
  String? _locationLabel;
  DateTime? _lookup;
  void _showPosition(LatLng point){
    _currentPosition=point;
    if(_labelPoint!=null && const Distance()(_labelPoint!,point)<120) return;
    if(_lookup!=null && DateTime.now().difference(_lookup!)<const Duration(minutes:1)){
      _locationLabel=null;
      return;
    }
    _labelPoint=point;
    _lookup=DateTime.now();
    _locationLabel=null;
    unawaited(QuickRideMaps.reverseGeocode(point).then((label){
      if(mounted && _labelPoint==point && _currentPosition!=null && const Distance()(_currentPosition!,point)<120){
        setState(()=>_locationLabel=label);
      }
    }).catchError((Object e){if(_labelPoint==point) _labelPoint=null;}));
  }

  Future<void> _detectCurrentPosition({bool silent=false}) async {
    try {
      if(!await LocationNotice.allow(context))return;
      final position = await QuickRideMaps.currentPosition();
      if (!mounted) return;
      setState(() {
        if(_message?.startsWith('Android location')==true || _message?.startsWith('GPS updates')==true || _message?.startsWith('Location unavailable')==true) _message=null;
        if (!silent || _currentPosition == null) _mapRecenterSignal++;
        _showPosition(LatLng(position.latitude, position.longitude));
      });
      if (!_online &&
          QuickRideBackend.isInitialized &&
          QuickRideAuth.currentUser != null &&
          position.accuracy <= 100) {
        try {
          await _invoke('record_offline_dispatch_location', {
            'latitude': position.latitude,
            'longitude': position.longitude,
            'accuracyM': position.accuracy,
            'recordedAt': position.timestamp.toUtc().toIso8601String(),
          });
        } catch (error) {
          debugPrint(
            'Offline dispatch location deferred (${error.runtimeType}).',
          );
        }
      }
    } catch (error) {
      if (mounted)
        setState(() {
          _message = error is StateError
              ? error.message
              : 'Location unavailable. Enable GPS and grant precise location permission to go online.';
        });
    }
  }

  Widget _captainMap({
    double height = 270,
    Map<String, dynamic>? offer,
  }) => SizedBox(
    height: height,
    child: ClipRRect(
      borderRadius: BorderRadius.zero,
      child: Stack(
        children: [
          QuickRideMapView(
            userAgentPackageName: 'com.alvzyo.ride.driver',
            key: const ValueKey('alvzyo-driver-map'),
            initialCenter: _currentPosition ?? const LatLng(22.5,79),
            initialZoom: _currentPosition==null?4:13.5,
            currentPosition: _currentPosition,
            cameraTarget: _currentPosition,
            followCurrentPosition: false,
            recenterSignal: _mapRecenterSignal,
          ),
          if(offer==null) Positioned(bottom:28,left:12,child:LocationRecovery(retry:(){
            unawaited(_detectCurrentPosition());
            if(_online){
              _locationSubscription?.cancel();
              _locationSubscription=null;
              _startLocationUpdates();
            }
          })),
          if(offer==null && _locationLabel!=null)
            Positioned(top:MediaQuery.paddingOf(context).top+8,left:12,right:56,
              child:IgnorePointer(child:Card(child:Padding(padding:const EdgeInsets.all(8),
                child:Text(_locationLabel!,maxLines:2,overflow:TextOverflow.ellipsis))))),
          if (offer != null)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 8,
              left: 12,
              right: 12,
              child: _OfferCountdown(
                key: ValueKey('map-offer-${offer['id']}'),
                expiresAt: DateTime.tryParse(offer['expires_at'].toString()),
                builder: (seconds) => Card(
                  child: ListTile(
                    leading: const Icon(Icons.notifications_active_outlined),
                    title: const Text('Incoming ride offer'),
                    trailing: const Text('Available'),
                    onTap: () => context.push(
                      '/offer/${Uri.encodeComponent(offer['id'].toString())}',
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            right: 12,
            bottom: 12,
            child: FloatingActionButton.small(
              heroTag: 'captain-map-recenter',
              onPressed: _detectCurrentPosition,
              child: const Icon(Icons.my_location_rounded),
            ),
          ),
        ],
      ),
    ),
  );

  void _startLocationUpdates() async {
    if(!mounted||!await LocationNotice.allow(context)||!mounted||!_online)return;
    if (_locationSubscription != null) return;
    _locationSubscription = QuickRideMaps.watchDriverPosition(active: _onTrip)
        .listen(
          (position) async {
            if (mounted) {
              setState(() {
                if(QuickRideMaps.validFix(position,maxAccuracy:50)) _showPosition(LatLng(position.latitude,position.longitude));
              });
            }
            try {
              await DriverLocation.publish(position, active: _onTrip);
            } catch (error) {
              if (mounted)
                setState(
                  () => _message =
                      'Location update failed. Check GPS and connection.',
                );
            }
          },
          onDone: () {
            _locationSubscription = null;
          },
          onError: (Object error) {
            if (mounted)
              setState(
                () => _message =
                    'GPS updates stopped. Check location permission and GPS.',
              );
          },
        );
  }

  Future<void> _transition(String action, String rideId,{String? stage}) async {
    String? reason;
    if(action=='cancel'){
      reason=await showDialog<String>(context:context,builder:(dialog)=>SimpleDialog(
        title:const Text('Cancel ride?'),
        children:[for(final item in ['Vehicle issue','Safety concern','Emergency',if(stage=='arrived') 'Customer no-show',if(stage!='arrived') 'Cannot reach pickup','Customer requested cancellation'])
          SimpleDialogOption(onPressed:()=>Navigator.pop(dialog,item),child:Text(item)),
          SimpleDialogOption(onPressed:()=>Navigator.pop(dialog),child:const Text('Keep ride'))]));
      if(reason==null || !mounted) return;
    }
    await _run(() async {
      final values = <String, dynamic>{'rideId': rideId,if(reason!=null)'reason':reason};
      if (action == 'complete') {
        values['deliveryCode'] = _otp.text.trim();
        if (_otp.text.isEmpty) {
          try {
            if(!mounted||!await LocationNotice.allow(context,interactive:true))return;
            final fix = await QuickRideMaps.currentPosition(forceRefresh: true);
            await _invoke('update_location', {
              'longitude': fix.longitude,
              'latitude': fix.latitude,
              'accuracyM': fix.accuracy,
              'recordedAt': fix.timestamp.toUtc().toIso8601String(),
            });
          } catch (_) {
            /* The server validates its most recent fix. */
          }
        }
      }
      if (action == 'start') values['pickupOtp'] = _otp.text.trim();
      Map<String, dynamic> response;
      try {
        response = await _invoke(action, values);
      } on FunctionException catch (e) {
        if (action != 'complete' ||
            !e.details.toString().contains('EARLY_CONFIRMATION_REQUIRED'))
          rethrow;
        if (!mounted) return;
        final reason = await showDialog<String>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: const Text('Complete trip early?'),
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'You are more than 200 m from the destination. Select a reason to confirm. The fare will use the recorded journey.',
                ),
              ),
              for (final reason in [
                'Passenger requested stop',
                'Route blocked',
                'Safety or emergency',
                'Vehicle issue',
              ])
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, reason),
                  child: Text(reason),
                ),
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Keep driving'),
              ),
            ],
          ),
        );
        if (reason == null || !mounted) return;
        response = await _invoke('complete', {
          ...values,
          'earlyReason': reason,
        });
      }
      if (action == 'start' || action == 'complete') _otp.clear();
      if (action == 'complete' && mounted) {
        final result = response['result'];
        final fare = result is Map ? result['final_fare'] : null;
        final message = completionMessage(fare);
        setState(() => _message = message);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 8),
          ),
        );
      }
    });
  }

  Future<void> _signIn() async {
    if (!QuickRideBackend.isInitialized) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Sign-in service is unavailable. Check your connection and try again.',
          ),
        ),
      );
      return;
    }
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await QuickRideAuth.signInWithGoogle(
        redirectTo: 'com.alvzyo.ride.driver://login-callback',
      );
    } catch (error) {
      if (mounted) {
        if (error is FunctionException &&
            error.details is Map &&
            error.details['error'] is Map) {
          final cause = error.details['error'];
          if (cause['code'] == 'OFFER_NOT_ACCEPTED') {
            setState(
              () => _message = 'Ride already assigned or no longer available.',
            );
            unawaited(_pollPendingOffers());
            return;
          }
          if (cause['code'] == 'RIDE_COMPLETION_FAILED' &&
              cause['message'].toString().contains('GPS')) {
            setState(
              () => _message =
                  'Unable to confirm the journey. Check GPS and retry or contact support.',
            );
            return;
          }
        }
        final safeDetails = QuickRideAuth.signInError(error);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(safeDetails)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _previewScreen() {
    return Scaffold(
      appBar: AppBar(title: const Text('Alvzyo Driver')),
      body: Column(
        children: [
          Expanded(child: _captainMap(height: double.infinity)),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Sign in to go online and receive nearby ride requests.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _busy ? null : _signIn,
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.login),
                    label: Text(_busy ? 'Signing in…' : 'Sign in with Google'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: const DriverBottomNavigationBar(currentIndex: 0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = QuickRideAuth.currentUser;
    if (!QuickRideBackend.isInitialized || user == null) {
      return _previewScreen();
    }

    if (_streamUser != user.id) {
      if (_verifiedProfile?['user_id'] != user.id) _verifiedProfile = null;
      _streamUser = user.id;
      _isNew = null;
      final db = QuickRideBackend.client;
      _profileStream = db
          .from('driver_profiles')
          .stream(primaryKey: ['user_id'])
          .eq('user_id', user.id);
      _offerStream = db
          .from('ride_offers')
          .stream(primaryKey: ['id'])
          .eq('driver_id', user.id)
          .order('offered_at', ascending: false)
          .limit(50);
      _chainOfferStream = db
          .from('ride_chain_offers')
          .stream(primaryKey: ['id'])
          .eq('driver_id', user.id)
          .order('expires_at', ascending: false)
          .limit(50);
      _ridesStream = db
          .from('rides')
          .stream(primaryKey: ['id'])
          .eq('driver_id', user.id)
          .order('created_at', ascending: false)
          .limit(50);
    }

    return Scaffold(
      body: SafeArea(
        top: false,
        bottom: false,
        child: StreamBuilder<List<Map<String, dynamic>>>(
          key: ValueKey(user.id),
          stream: _profileStream,
          builder: (context, snapshot) {
            final fresh = snapshot.data?.isNotEmpty == true
                ? snapshot.data!.first
                : null;
            if (snapshot.hasError || snapshot.connectionState == ConnectionState.done) _scheduleRetry();
            if (fresh != null &&
                fresh['user_id'] == user.id &&
                !snapshot.hasError &&
                snapshot.connectionState == ConnectionState.active) {
              _verifiedProfile = fresh;
              _retries = 0;
              _retryTimer?.cancel();
              _retryTimer = null;
            }
            final recovering =
                snapshot.hasError || snapshot.connectionState != ConnectionState.active;
            final driver = recovering ? _verifiedProfile : fresh;
            if (snapshot.connectionState == ConnectionState.waiting &&
                driver == null) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError && driver == null) return _profileError();
            if (driver == null) {
              _isNew ??= _invoke(
                'onboarding_state',
              ).then((row) => row['registered'] == false);
              return FutureBuilder<bool>(
                future: _isNew,
                builder: (_, check) {
                  if (check.connectionState != ConnectionState.done)
                    return const Center(child: CircularProgressIndicator());
                  if (check.data != true) {
                    _scheduleRetry();
                    return _profileError();
                  }
                  return _applicationForm();
                },
              );
            }
            _isNew = null;
            final status = driver['verification_status'].toString();
            if (status != 'approved')
              return recovering ? _profileError() : _pendingApproval(status);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!recovering && mounted && _streamUser == driver['user_id'])
                unawaited(_syncAvailabilityFromProfile(driver));
            });

            return RefreshIndicator(
              onRefresh: () async {
                _retries = 0;
                _retryProfile();
                setState(() => _offerDetailsCache.clear());
                await _pollPendingOffers();
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  StreamBuilder<List<Map<String, dynamic>>>(
                    stream: _offerStream,
                    builder: (context, offerSnapshot) {
                      _offerRealtimeFailed = offerSnapshot.hasError || offerSnapshot.connectionState != ConnectionState.active;
                      final sourceRows =
                          offerSnapshot.hasData && !_offerRealtimeFailed
                          ? offerSnapshot.data!
                          : _polledOffers;
                      final rows = sourceRows
                          .where(
                            (row) =>
                                row['status'] == 'pending' &&
                                DateTime.tryParse(
                                      row['expires_at'].toString(),
                                    )?.isAfter(DateTime.now()) ==
                                    true,
                          )
                          .toList();
                      QuickRideNotifications.shownOffers = rows
                          .map((row) => row['id'].toString())
                          .toSet();
                      if (driver['availability_status']=='online') {
                        for (final row in rows) {
                          if (row['driver_id']==user.id) {
                            unawaited(OfferTones.alert(row['id'].toString(),row['expires_at']));
                          }
                        }
                      }
                      return Column(
                        children: [
                          AnnotatedRegion<SystemUiOverlayStyle>(
                            value: const SystemUiOverlayStyle(
                              statusBarColor: Colors.transparent,
                              statusBarIconBrightness: Brightness.dark,
                              statusBarBrightness: Brightness.light,
                            ),
                            child: _captainMap(
                              height: 290,
                              offer: rows.firstOrNull,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (offerSnapshot.hasError && !_offerPollReady)
                            const Text(
                              'Ride offer updates are temporarily unavailable.',
                            ),
                          ...rows.map(_offerCard),
                        ],
                      );
                    },
                  ),

                  const SizedBox(height: 12),
                  if (recovering)
                    const ListTile(
                      leading: Icon(Icons.cloud_off),
                      title: Text('Reconnecting automatically…'),
                    )
                  else
                    _availabilityCard(),
                  const SizedBox(height: 12),
                  if (_message != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _message!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ],
                  StreamBuilder<List<Map<String, dynamic>>>(
                    stream: _chainOfferStream,
                    builder: (context, chainSnapshot) {
                      final rows = (chainSnapshot.data ?? [])
                          .where(
                            (row) =>
                                row['status'] == 'offered' &&
                                DateTime.tryParse(
                                      row['expires_at'].toString(),
                                    )?.isAfter(DateTime.now()) ==
                                    true,
                          )
                          .toList();
                      if (driver['availability_status']=='busy'||driver['availability_status']=='online') {
                        for (final row in rows) {
                          if(row['driver_id']==user.id) {
                            unawaited(OfferTones.alert(row['id'].toString(),row['expires_at']));
                          }
                        }
                      }
                      if (chainSnapshot.hasError)
                        return const Text(
                          'Next-ride updates are temporarily unavailable.',
                        );
                      if (!chainSnapshot.hasData)
                        return const LinearProgressIndicator();
                      if (rows.isEmpty) return const SizedBox.shrink();
                      return Column(
                        children: [
                          Text(
                            'Next rides near your destination',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          ...rows.map(_chainOfferCard),
                        ],
                      );
                    },
                  ),
                  StreamBuilder<List<Map<String, dynamic>>>(
                    stream: _ridesStream,
                    builder: (context, rideSnapshot) {
                      QuickRideNotifications.visibleDriverRides.clear();
                      if (rideSnapshot.hasError)
                        return const Text(
                          'Ride status is temporarily unavailable.',
                        );
                      if (!rideSnapshot.hasData)
                        return const LinearProgressIndicator();
                      final active = rideSnapshot.data!.where((row) {
                        final status = row['status']?.toString();
                        if (const {
                          'accepted',
                          'driver_arriving',
                          'arrived',
                          'in_progress',
                        }.contains(status))
                          return true;
                        if (status == 'cancelled') {
                          final cancelledAt = DateTime.tryParse(
                            row['cancelled_at']?.toString() ?? '',
                          );
                          return cancelledAt != null &&
                              DateTime.now().difference(cancelledAt.toLocal()) <
                                  const Duration(minutes: 10);
                        }
                        return false;
                      }).toList();
                      QuickRideNotifications.visibleDriverRides = {
                        for (final ride in active)
                          if (ride['shared_auto_trip_id'] == null)
                            ride['id'].toString(): ride['status'].toString(),
                      };
                      if(active.isEmpty){
                        final completed=rideSnapshot.data!.where((r)=>r['status']=='completed' && r['final_fare'] is num && DateTime.tryParse(r['completed_at']?.toString()??'')?.isAfter(DateTime.now().subtract(const Duration(minutes:10)))==true).firstOrNull;
                        return completed==null ? const SizedBox.shrink():ListTile(
                          leading:const Icon(Icons.check_circle_outline),
                          title:Text(completionMessage(completed['final_fare'])));
                      }
                      final sharedTripIds = active
                          .where((row) => row['shared_auto_trip_id'] != null)
                          .map((row) => row['shared_auto_trip_id'].toString())
                          .toSet();
                      final sharedRideIds = active
                          .where((row) => row['shared_auto_trip_id'] != null)
                          .map((row) => row['id'].toString())
                          .toSet();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (sharedTripIds.isNotEmpty) ...[
                            Text(
                              'Shared Auto trips',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            ...sharedTripIds.map((tripId) {
                              final leadRideId = active
                                  .firstWhere(
                                    (row) =>
                                        row['shared_auto_trip_id'].toString() ==
                                        tripId,
                                  )['id']
                                  .toString();
                              return _sharedAutoTripCard(tripId, leadRideId);
                            }),
                          ],
                          ...active
                              .where(
                                (row) => !sharedRideIds.contains(
                                  row['id'].toString(),
                                ),
                              )
                              .map(_activeRideCard),
                        ],
                      );
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: const DriverBottomNavigationBar(currentIndex: 0),
    );
  }

  Widget _applicationForm() => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      Text(
        'Driver onboarding',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const Text(
        'Submit your vehicle details. Your operating area is detected automatically from GPS when you go online after approval.',
      ),
      const SizedBox(height: 16),
      DropdownButtonFormField<int>(
        initialValue: _categoryId,
        decoration: const InputDecoration(labelText: 'Vehicle category'),
        items: _categories
            .map(
              (row) => DropdownMenuItem(
                value: (row['id'] as num).toInt(),
                child: Text(row['name'].toString()),
              ),
            )
            .toList(),
        onChanged: _busy
            ? null
            : (value) => setState(() => _categoryId = value),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _registration,
        decoration: const InputDecoration(labelText: 'Vehicle registration'),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _make,
        decoration: const InputDecoration(labelText: 'Vehicle make'),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _model,
        decoration: const InputDecoration(labelText: 'Vehicle model'),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _color,
        decoration: const InputDecoration(
          labelText: 'Vehicle colour (optional)',
        ),
      ),
      const SizedBox(height: 8),
      if (_message != null) Text(_message!),
      FilledButton(
        onPressed: _busy || _categories.isEmpty ? null : _apply,
        child: _busy
            ? const CircularProgressIndicator()
            : const Text('Submit driver application'),
      ),
    ],
  );

  Widget _pendingApproval(String status) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const Icon(Icons.hourglass_top, size: 48),
      Text(
        'Driver application: $status',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const Text(
        'Admin verification and approved documents are required before going online. Your service area will be detected automatically from GPS.',
      ),
      const SizedBox(height: 12),
      _documentsPanel(),
      const SizedBox(height: 12),
      if (_message != null) Text(_message!),
    ],
  );

  Widget _availabilityCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _changingAvailability ? (_online ? 'Going offline…' : 'Connecting…') : context.tr(_online ? 'You are online' : 'You are offline'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: _busy || _changingAvailability || _online ? null : () => _setOnline(true),
                child: Text(context.tr('Go online')),
              ),
              OutlinedButton(
                onPressed: _busy || _changingAvailability || !_online ? null : () => _setOnline(false),
                child: Text(context.tr('Go offline')),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _offerCard(Map<String, dynamic> offer) {
    return _OfferCountdown(
      key: ValueKey(offer['id']),
      expiresAt: DateTime.tryParse(offer['expires_at'].toString()),
      builder: (seconds) => _offerDetailsCard(offer, seconds),
    );
  }

  Widget _offerDetailsCard(Map<String, dynamic> offer, int secondsLeft) {
    final offerId = offer['id'].toString();
    if (_offerDetailsCache.length >= 60 &&
        !_offerDetailsCache.containsKey(offerId))
      _offerDetailsCache.remove(_offerDetailsCache.keys.first);
    final future = _offerDetailsCache.putIfAbsent(
      offerId,
      () => _invoke('get_offer_details', {'offerId': offerId}),
    );
    return FutureBuilder<Map<String, dynamic>>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Card(
            child: ListTile(
              leading: const Icon(Icons.warning_amber_rounded),
              title: const Text('New ride request'),
              subtitle: const Text(
                'Ride details could not be loaded. Open the notification or pull down to retry.',
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: LinearProgressIndicator(),
            ),
          );
        }
        final ride = Map<String, dynamic>.from(snapshot.data!['ride'] as Map);
        final expired = secondsLeft <= 0;
        final fare = ride['estimated_fare'];
        final distance = ride['estimated_distance_m'] as num?;
        final duration = ride['estimated_duration_s'] as num?;
        final rideId = ride['id'].toString();

        return Card(
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (ride['parcel_description'] != null)
                  Text("Parcel · ${ride['parcel_description']}"),
                if (!_online) Text(context.tr('You are offline')),
                Row(
                  children: [
                    const Icon(
                      Icons.notifications_active_rounded,
                      color: Color(0xFF17885C),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'New ${ride['vehicle_category_name'] ?? 'ride'} request',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    Text(
                      expired ? 'Expired' : 'Available',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: expired
                            ? Theme.of(context).colorScheme.error
                            : const Color(0xFF17885C),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('Pickup: ${ride['pickup_address'] ?? 'Unavailable'}'),
                const SizedBox(height: 4),
                if (ride['approach'] case final Map info)
                  PickupDistance(key: ValueKey(rideId), approach: info),
                Text(
                  'Destination: ${ride['destination_address'] ?? 'Unavailable'}',
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: [
                    Text(
                      fare is num
                          ? '₹${fare.toStringAsFixed(0)}'
                          : 'Fare pending',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      distance == null
                          ? 'Trip distance pending'
                          : 'Trip · ${(distance.toDouble() / 1000).toStringAsFixed(1)} km',
                    ),
                    Text(
                      duration == null
                          ? 'Time pending'
                          : '${(duration.toDouble() / 60).ceil()} min',
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _busy || expired
                            ? null
                            : () => _run(() async {
                                unawaited(OfferTones.stop(offerId));
                                await _invoke('accept_offer', {
                                  'offerId': offerId,
                                });
                                if (mounted)
                                  context.go(
                                    '/ride/${Uri.encodeComponent(rideId)}/navigation',
                                  );
                              }),
                        icon: const Icon(Icons.check_circle_outline_rounded),
                        label: Text(
                          context.tr(_online ? 'Accept' : 'Go live & accept'),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF17885C),
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(48),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _busy || expired
                            ? null
                            : () => _run(() async {
                                unawaited(OfferTones.stop(offerId));
                                await _invoke('reject_offer', {
                                  'offerId': offerId,
                                });
                                if (mounted)
                                  setState(
                                    () => _offerDetailsCache.remove(offerId),
                                  );
                              }),
                        icon: const Icon(Icons.close_rounded),
                        label: Text(context.tr('Reject')),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () =>
                        context.push('/offer/${Uri.encodeComponent(offerId)}'),
                    child: const Text('View full offer'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _chainOfferCard(Map<String, dynamic> offer) => Card(
    child: ListTile(
      leading: const Icon(Icons.alt_route),
      title: const Text('Potential next ride'),
      subtitle: Text(
        'Near your current destination · expires ' +
            offer['expires_at'].toString(),
      ),
      trailing: PopupMenuButton<String>(
        enabled: !_busy,
        onSelected: (action) => _run(() async {
          unawaited(OfferTones.stop(offer['id'].toString()));
          await _invoke(action, {'chainOfferId': offer['id'].toString()});
        }),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'preaccept_chain', child: Text('Pre-accept')),
          PopupMenuItem(value: 'reject_chain', child: Text('Reject')),
        ],
      ),
    ),
  );

  Future<void> _openEmergencyDialer(String rideId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Emergency assistance'),
        content: const Text(
          'For an immediate emergency in India, call 112. '
          'Alvzyo will try to record an SOS event for this assigned ride, '
          'then open your phone dialer. You must confirm the call in the dialer. '
          'Alvzyo is not an emergency dispatch service.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Open 112 dialer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    var recorded = false;
    try {
      await _invoke('safety_event', {
        'rideId': rideId,
      }).timeout(const Duration(seconds: 3));
      recorded = true;
    } catch (_) {
      // Public emergency access must not depend on platform connectivity.
    }
    var dialerOpened = false;
    try {
      dialerOpened = await launchUrl(Uri(scheme: 'tel', path: '112'));
    } catch (_) {
      dialerOpened = false;
    }
    if (!mounted) return;
    final message = !dialerOpened
        ? 'Could not open the phone dialer. Please dial 112 manually.'
        : recorded
        ? 'SOS event recorded. Confirm the emergency call in your phone dialer.'
        : 'Emergency dialer opened. SOS could not be recorded; confirm the call in your phone dialer.';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _sharedAutoTripCard(String tripId, String fallbackRideId) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _invoke('get_shared_auto_trip', {'rideId': fallbackRideId}),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: const Text(
                'Shared Auto route is temporarily unavailable.',
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: LinearProgressIndicator(),
            ),
          );
        }
        final trip = Map<String, dynamic>.from(
          snapshot.data!['shared_auto_trip'] as Map? ?? const {},
        );
        final bookings = (trip['bookings'] as List<dynamic>? ?? [])
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
        final stops =
            (trip['stops'] as List<dynamic>? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map))
                .toList()
              ..sort(
                (a, b) => (a['sequence_index'] as num).compareTo(
                  b['sequence_index'] as num,
                ),
              );
        final pendingStops = stops
            .where((stop) => !['completed', 'skipped'].contains(stop['status']))
            .toList();
        final currentStop = pendingStops.isEmpty ? null : pendingStops.first;
        final reservedSeats = (trip['reserved_seats'] as num?)?.toInt() ?? 0;
        final seatCapacity = (trip['seat_capacity'] as num?)?.toInt() ?? 3;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.groups_2_outlined),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Shared Auto · ${reservedSeats}/${seatCapacity} passengers',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                Text('Trip status: ${trip['status'] ?? 'unknown'}'),
                const SizedBox(height: 8),
                Text(
                  'Combined pickup and drop-off route',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                if (stops.isEmpty)
                  const Text('No route stops are available yet.'),
                ...stops.map((stop) {
                  final stopId = (stop['id'] as num).toInt();
                  final rideId = stop['ride_id'].toString();
                  final booking = bookings.firstWhere(
                    (item) => item['ride_id'].toString() == rideId,
                    orElse: () => <String, dynamic>{},
                  );
                  final passengers =
                      (booking['passenger_count'] as num?)?.toInt() ?? 1;
                  final isCurrent =
                      currentStop != null && currentStop['id'] == stop['id'];
                  final isPickup = stop['stop_type'] == 'pickup';
                  final status = stop['status'].toString();
                  final rideStatus = booking['ride_status']?.toString() ?? '';
                  final stopLabel = isPickup ? 'Pickup' : 'Drop-off';
                  final icon = status == 'completed'
                      ? Icons.check_circle_outline
                      : status == 'skipped'
                      ? Icons.skip_next_outlined
                      : isPickup
                      ? Icons.person_pin_circle_outlined
                      : Icons.flag_outlined;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            icon,
                            color: status == 'completed' ? Colors.green : null,
                          ),
                          title: Text(
                            '${stop['sequence_index']}. $stopLabel · ${isPickup ? '$passengers passenger(s)' : 'Booking'}',
                          ),
                          subtitle: Text(
                            '${stop['address']} · ${status.replaceAll('_', ' ')}',
                          ),
                          trailing: isCurrent
                              ? IconButton(
                                  tooltip: 'Navigate to this stop',
                                  onPressed: () =>
                                      context.push('/ride/$rideId/navigation'),
                                  icon: const Icon(Icons.navigation_rounded),
                                )
                              : null,
                        ),
                        if (isCurrent &&
                            status == 'pending' &&
                            isPickup &&
                            rideStatus == 'accepted')
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                    await _invoke('arriving', {
                                      'rideId': rideId,
                                    });
                                  }),
                            child: const Text('On the way to pickup'),
                          ),
                        if (isCurrent &&
                            status == 'pending' &&
                            isPickup &&
                            rideStatus == 'driver_arriving')
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                    await _invoke('arrived', {
                                      'rideId': rideId,
                                    });
                                    await _invoke('set_shared_stop_status', {
                                      'sharedAutoTripId': tripId,
                                      'stopId': stopId,
                                      'status': 'arrived',
                                    });
                                  }),
                            child: const Text('Arrived at pickup'),
                          ),
                        if (isCurrent &&
                            status == 'pending' &&
                            isPickup &&
                            rideStatus == 'arrived')
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                    await _invoke('set_shared_stop_status', {
                                      'sharedAutoTripId': tripId,
                                      'stopId': stopId,
                                      'status': 'arrived',
                                    });
                                  }),
                            child: const Text('Confirm pickup location'),
                          ),
                        if (isCurrent && status == 'arrived' && isPickup)
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                controller: _otp,
                                keyboardType: TextInputType.number,
                                maxLength: 4,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                ],
                                decoration: const InputDecoration(
                                  labelText: '4-digit customer pickup PIN',
                                  counterText: '',
                                ),
                              ),
                              FilledButton(
                                onPressed: _busy
                                    ? null
                                    : () => _run(() async {
                                        await _invoke('start', {
                                          'rideId': rideId,
                                          'pickupOtp': _otp.text.trim(),
                                        });
                                        _otp.clear();
                                        await _invoke(
                                          'set_shared_stop_status',
                                          {
                                            'sharedAutoTripId': tripId,
                                            'stopId': stopId,
                                            'status': 'completed',
                                          },
                                        );
                                      }),
                                child: const Text(
                                  'Verify OTP & pick up passenger',
                                ),
                              ),
                            ],
                          ),
                        if (isCurrent &&
                            status == 'pending' &&
                            !isPickup &&
                            rideStatus == 'in_progress')
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                    await _invoke('set_shared_stop_status', {
                                      'sharedAutoTripId': tripId,
                                      'stopId': stopId,
                                      'status': 'arrived',
                                    });
                                  }),
                            child: const Text('Arrived at drop-off'),
                          ),
                        if (isCurrent && status == 'arrived' && !isPickup)
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                    await _invoke('complete', {
                                      'rideId': rideId,
                                    });
                                    await _invoke('set_shared_stop_status', {
                                      'sharedAutoTripId': tripId,
                                      'stopId': stopId,
                                      'status': 'completed',
                                    });
                                  }),
                            child: const Text('Complete passenger drop-off'),
                          ),
                      ],
                    ),
                  );
                }),
                if (currentStop == null)
                  const ListTile(
                    leading: Icon(Icons.check_circle, color: Colors.green),
                    title: Text(
                      'All shared passengers have completed their trips.',
                    ),
                  ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _openEmergencyDialer(fallbackRideId),
                  icon: const Icon(Icons.call_rounded),
                  label: Text(context.tr('Emergency · Call 112')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _activeRideCard(Map<String, dynamic> ride) {
    final id = ride['id'].toString();
    final status = ride['status'].toString();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Ride ' + id, style: Theme.of(context).textTheme.titleMedium),
            Text('Status: ' + status.replaceAll('_', ' ')),
            if (ride['parcel_description'] != null)
              Text("Parcel · ${ride['parcel_description']}"),
            if (status == 'cancelled')
              const ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.info_outline_rounded),
                title: Text('This ride was cancelled.'),
                subtitle: Text(
                  'The ride has been removed from your active work.',
                ),
              ),
            if (status == 'cancelled' && ride['final_fare'] is num)
              Text(
                'Final fare ₹${(ride['final_fare'] as num).toStringAsFixed(2)}',
              ),
            if (ride['pickup_address'] != null)
              Text('Pickup: ' + ride['pickup_address'].toString()),
            if (ride['destination_address'] != null)
              Text('Destination: ' + ride['destination_address'].toString()),
            const SizedBox(height: 8),
            if (status == 'accepted' || status == 'driver_arriving')
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => context.push('/ride/$id/navigation'),
                icon: const Icon(Icons.navigation_rounded),
                label: Text(
                  status == 'in_progress'
                      ? 'Navigate to destination'
                      : 'Navigate to pickup',
                ),
              ),
            if (status == 'accepted')
              FilledButton(
                onPressed: _busy ? null : () => _transition('arriving', id),
                child: Text(context.tr('I am on the way')),
              ),
            if (status == 'driver_arriving')
              FilledButton(
                onPressed: _busy ? null : () => _transition('arrived', id),
                child: Text(context.tr('I have arrived')),
              ),
            if (status == 'arrived') ...[
              TextField(
                controller: _otp,
                keyboardType: TextInputType.number,
                maxLength: 4,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: '4-digit customer pickup PIN',
                  counterText: '',
                ),
              ),
              FilledButton(
                onPressed: _busy ? null : () => _transition('start', id),
                child: Text(context.tr('Start trip')),
              ),
            ],
            if (status == 'in_progress') ...[
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => context.push('/ride/$id/navigation'),
                icon: const Icon(Icons.navigation_rounded),
                label: Text(context.tr('Navigate to destination')),
              ),
              if (ride['parcel_description'] != null)
                TextField(
                  controller: _otp,
                  maxLength: 6,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Recipient delivery code',
                  ),
                ),
              FilledButton(
                onPressed: _busy ? null : () => _transition('complete', id),
                child: Text(context.tr('Complete trip')),
              ),
            ],
            const SizedBox(height: 8),
            if (status != 'cancelled')
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openEmergencyDialer(id),
                icon: const Icon(Icons.call_rounded),
                label: Text(context.tr('Emergency · Call 112')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
              ),
            if (['accepted', 'driver_arriving', 'arrived'].contains(status))
              TextButton(
                onPressed: _busy ? null : () => _transition('cancel', id,stage:status),
                child: Text(context.tr('Cancel ride')),
              ),
          ],
        ),
      ),
    );
  }
}

class _OfferCountdown extends StatefulWidget {
  const _OfferCountdown({
    super.key,
    required this.expiresAt,
    required this.builder,
  });
  final DateTime? expiresAt;
  final Widget Function(int secondsLeft) builder;

  @override
  State<_OfferCountdown> createState() => _OfferCountdownState();
}

class _OfferCountdownState extends State<_OfferCountdown> {
  Timer? _timer;
  int get _remaining =>
      ((widget.expiresAt?.difference(DateTime.now()).inMilliseconds ?? 0) /
              1000)
          .ceil()
          .clamp(0, 3600);

  @override
  void initState() {
    super.initState();
    if (_remaining > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() {});
        if (_remaining == 0) timer.cancel();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _remaining == 0 ? const SizedBox.shrink() : widget.builder(_remaining);
}

String completionMessage(Object? fare) => fare is num
    ? 'Trip completed · Final fare ₹${fare.toStringAsFixed(2)}'
    : 'Trip completed. Check My Rides for the final fare.';
