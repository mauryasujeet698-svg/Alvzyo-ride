import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

@pragma('vm:entry-point')
Future<void> quickRideFirebaseBackgroundHandler(RemoteMessage message) async {
  // Background delivery is handled by the operating system for notification
  // messages. Keep this entry point initialized for data-only message support.
  if (Firebase.apps.isEmpty) {
    const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
    const appId = String.fromEnvironment('FIREBASE_APP_ID');
    const senderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
    const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
    if (apiKey.isNotEmpty &&
        appId.isNotEmpty &&
        senderId.isNotEmpty &&
        projectId.isNotEmpty) {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: apiKey,
          appId: appId,
          messagingSenderId: senderId,
          projectId: projectId,
        ),
      );
    }
  }
}

class QuickRideNotifications {
  QuickRideNotifications._();

  static bool _initialized = false;
  static bool _inboxLoaded = false;
  static final ValueNotifier<List<Map<String, dynamic>>> inbox =
      ValueNotifier<List<Map<String, dynamic>>>(const []);
  static String? _appRole;
  static FirebaseMessaging? _messaging;
  static StreamSubscription<AuthState>? _authSubscription;
  static StreamSubscription<String>? _tokenSubscription;
  static String? _currentFcmToken;
  static Timer? _retry;
  static int _attempt = 0;
  static bool _registering = false;
  static bool _signingOut = false;
  static StreamSubscription<String>? _unregistered;

  static void _retryLater() {
    if (_signingOut || _attempt >= 6 || _retry?.isActive == true) return;
    _retry = Timer(
      Duration(seconds: 2 << _attempt++),
      () => unawaited(_registerToken()),
    );
  }

  static Future<void> _remove(String target) async {
    final user = QuickRideBackend.client.auth.currentUser;
    if (user == null) return;
    try {
      await QuickRideBackend.client
          .from('device_push_tokens')
          .delete()
          .eq('user_id', user.id)
          .eq('app_role', _appRole!)
          .eq('token', target);
    } catch (error) {
      debugPrint('Device removal failed (${error.runtimeType}).');
    }
  }

  static AppLifecycleListener? _lifecycleListener;
  static StreamSubscription<RemoteMessage>? _openedSubscription;
  static StreamSubscription<RemoteMessage>? _foregroundSubscription;
  static RemoteMessage? _initialMessage;
  static final StreamController<RemoteMessage> _openedMessages =
      StreamController<RemoteMessage>.broadcast();
  static final StreamController<RemoteMessage> _foregroundMessages =
      StreamController<RemoteMessage>.broadcast();

  static Stream<RemoteMessage> get openedMessages => _openedMessages.stream;
  static Stream<RemoteMessage> get foregroundMessages =>
      _foregroundMessages.stream;

  static Future<bool> initialize({required String appRole}) async {
    if (!const {'customer', 'driver', 'admin'}.contains(appRole)) {
      throw ArgumentError.value(
        appRole,
        'appRole',
        'Unsupported Alvzyo Ride app role',
      );
    }
    // Local inbox hydration is not required for app startup.
    unawaited(_loadInbox());
    if (_initialized) return true;
    if (!QuickRideBackend.isInitialized ||
        kIsWeb ||
        !const {
          TargetPlatform.android,
          TargetPlatform.iOS,
        }.contains(defaultTargetPlatform)) {
      return false;
    }

    const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
    const appId = String.fromEnvironment('FIREBASE_APP_ID');
    const senderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
    const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
    if (apiKey.isEmpty ||
        appId.isEmpty ||
        senderId.isEmpty ||
        projectId.isEmpty) {
      debugPrint(
        'Alvzyo Ride push notifications are not configured for this build.',
      );
      return false;
    }

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
          options: const FirebaseOptions(
            apiKey: apiKey,
            appId: appId,
            messagingSenderId: senderId,
            projectId: projectId,
          ),
        );
      }

      _appRole = appRole;
      _messaging = FirebaseMessaging.instance;
      FirebaseMessaging.onBackgroundMessage(quickRideFirebaseBackgroundHandler);

      _tokenSubscription ??= _messaging!.onRegistered.listen((fid) {
        if (_signingOut || QuickRideBackend.client.auth.currentUser == null)
          return;
        _currentFcmToken = fid;
        unawaited(_registerToken(token: fid));
      }, onError: (Object _) => _retryLater());
      _unregistered ??= _messaging!.onUnregistered.listen((fid) {
        if (_currentFcmToken == fid) _currentFcmToken = null;
        unawaited(_remove(fid));
      });

      _openedSubscription ??= FirebaseMessaging.onMessageOpenedApp.listen(
        _openedMessages.add,
      );
      _foregroundSubscription ??= FirebaseMessaging.onMessage.listen(
        _foregroundMessages.add,
      );
      try {
        _initialMessage = await _messaging!.getInitialMessage().timeout(
          const Duration(seconds: 4),
          onTimeout: () => null,
        );
      } catch (error) {
        debugPrint('Launch notification unavailable (${error.runtimeType}).');
      }

      _authSubscription ??= QuickRideBackend.client.auth.onAuthStateChange
          .listen((state) {
            final user = state.session?.user;
            if (user != null && state.event == AuthChangeEvent.signedIn) {
              _signingOut = false;
              _attempt = 0;
              unawaited(_requestAndRegister());
            }
          });
      _lifecycleListener ??= AppLifecycleListener(
        onResume: () => unawaited(_registerToken()),
      );
      _initialized = true;
      final user = QuickRideBackend.client.auth.currentUser;
      // Permission prompts and token registration must never block startup.
      if (user != null) unawaited(_requestAndRegister());
      return true;
    } catch (error) {
      debugPrint('Push initialization failed (${error.runtimeType}).');
      return false;
    }
  }

  static Future<String?> requestPermission() async {
    final messaging = _messaging;
    if (messaging == null) return null;
    final settings = await messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    if (_allowsNotifications(settings)) {
      unawaited(_registerToken());
    }
    return settings.authorizationStatus.name;
  }

  static Future<String?> getPermissionStatus() async {
    final messaging = _messaging;
    if (messaging == null) return null;
    final settings = await messaging.getNotificationSettings();
    return settings.authorizationStatus.name;
  }

  static Future<void> _loadInbox() async {
    if (_inboxLoaded) return;
    final prefs = await SharedPreferences.getInstance();
    final values =
        prefs.getStringList('quick_ride_notification_inbox') ?? const [];
    final messages = <Map<String, dynamic>>[];
    for (final value in values) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) messages.add(Map<String, dynamic>.from(decoded));
      } catch (_) {
        // Ignore one damaged local entry without losing the rest of the inbox.
      }
    }
    inbox.value = messages.take(50).toList(growable: false);
    _inboxLoaded = true;
  }

  static Future<void> _saveInbox() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'quick_ride_notification_inbox',
      inbox.value.map(jsonEncode).toList(growable: false),
    );
  }

  static Future<void> _acknowledge(Map<String, dynamic> data) async {
    if (data['receipt'] == null || data['device_id'] == null) return;
    try {
      await QuickRideBackend.client.rpc(
        'acknowledge_announcement',
        params: {'p_receipt': data['receipt'], 'p_device': data['device_id']},
      );
    } catch (error) {
      debugPrint('Receipt unavailable (${error.runtimeType}).');
    }
  }

  static Future<void> recordMessage(RemoteMessage message) async {
    unawaited(_acknowledge(message.data));
    await _loadInbox();
    final id =
        message.messageId ??
        '${message.sentTime?.millisecondsSinceEpoch ?? DateTime.now().millisecondsSinceEpoch}-${message.hashCode}';
    final data = Map<String, dynamic>.from(message.data);
    final entry = <String, dynamic>{
      'id': id,
      'title': message.notification?.title ?? 'Alvzyo Rides',
      'body': message.notification?.body ?? 'You have an update.',
      'data': data,
      'received_at': DateTime.now().toIso8601String(),
      'is_read': false,
    };
    inbox.value = [
      entry,
      ...inbox.value.where((item) => item['id'] != id),
    ].take(50).toList(growable: false);
    await _saveInbox();
  }

  static Future<void> markRead(String id) async {
    await _loadInbox();
    inbox.value = inbox.value
        .map(
          (item) => item['id'] == id
              ? <String, dynamic>{...item, 'is_read': true}
              : item,
        )
        .toList(growable: false);
    await _saveInbox();
  }

  static Future<void> clearInbox() async {
    inbox.value = const [];
    _inboxLoaded = true;
    await _saveInbox();
  }

  static Future<RemoteMessage?> consumeInitialMessage() async {
    final value = _initialMessage;
    _initialMessage = null;
    return value;
  }

  static bool _allowsNotifications(NotificationSettings settings) =>
      settings.authorizationStatus == AuthorizationStatus.authorized ||
      settings.authorizationStatus == AuthorizationStatus.provisional;

  static Future<void> _requestAndRegister() async {
    try {
      await requestPermission();
    } catch (error) {
      _retryLater();
    }
  }

  static Future<void> _registerToken({String? token}) async {
    final messaging = _messaging;
    final user = QuickRideBackend.client.auth.currentUser;
    if (messaging == null || user == null || _signingOut) return;
    if (token == null && _registering) return;
    if (token == null) _registering = true;
    try {
      final settings = await messaging.getNotificationSettings();
      if (_signingOut ||
          QuickRideBackend.client.auth.currentUser?.id != user.id)
        return;
      if (!_allowsNotifications(settings)) {
        if (_currentFcmToken case final String previous)
          await _remove(previous);
        return;
      }
      if (token == null) {
        await messaging.register().timeout(const Duration(seconds: 15));
      } else if (token.isNotEmpty && _currentFcmToken == token) {
        await _saveToken(user.id, token);
      }
    } catch (error) {
      debugPrint('Push registration failed (${error.runtimeType}).');
      _retryLater();
    } finally {
      if (token == null) _registering = false;
    }
  }

  static Future<void> _saveToken(String userId, String token) async {
    if (!QuickRideBackend.isInitialized || _appRole == null) return;
    final platform = defaultTargetPlatform == TargetPlatform.iOS
        ? 'ios'
        : 'android';
    for (var attempt = 0; attempt < 2; attempt++) {
      if (QuickRideBackend.client.auth.currentUser?.id != userId ||
          _currentFcmToken != token) {
        return;
      }
      try {
        await QuickRideBackend.client.from('device_push_tokens').upsert({
          'user_id': userId,
          'token': token,
          'target_kind': 'fid',
          'app_role': _appRole,
          'platform': platform,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, onConflict: 'token');
        _retry?.cancel();
        _attempt = 0;
        final prefs = await SharedPreferences.getInstance();
        final key = 'registered_target_$_appRole';
        final previous = prefs.getString(key);
        if (previous != null && previous != token) await _remove(previous);
        if (_signingOut || _currentFcmToken != token) {
          await _remove(token);
          return;
        }
        await prefs.setString(key, token);
        debugPrint(
          'Alvzyo push installation registered for app role: $_appRole',
        );
        return;
      } catch (error) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(seconds: 2));
        } else {
          _retryLater();
          debugPrint(
            'Registration failed for $_appRole (${error.runtimeType}).',
          );
        }
      }
    }
  }

  static Future<void> unregisterCurrentDevice() async {
    if (!_initialized || !QuickRideBackend.isInitialized) return;
    final user = QuickRideBackend.client.auth.currentUser;
    if (user == null) return;
    _signingOut = true;
    _retry?.cancel();
    final prefs = await SharedPreferences.getInstance();
    final key = 'registered_target_$_appRole';
    final target = _currentFcmToken ?? prefs.getString(key);
    _currentFcmToken = null;
    if (target != null) await _remove(target);
    await prefs.remove(key);
    await clearInbox();
    try {
      await _messaging?.unregister();
    } catch (error) {
      debugPrint('FCM unregister failed (${error.runtimeType}).');
    }
  }

  static Future<void> dispose() async {
    _retry?.cancel();
    await _unregistered?.cancel();
    _unregistered = null;
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    await _authSubscription?.cancel();
    await _tokenSubscription?.cancel();
    await _openedSubscription?.cancel();
    await _foregroundSubscription?.cancel();
    _authSubscription = null;
    _tokenSubscription = null;
    _currentFcmToken = null;
    _openedSubscription = null;
    _foregroundSubscription = null;
    _messaging = null;
    _appRole = null;
    _initialized = false;
  }
}
