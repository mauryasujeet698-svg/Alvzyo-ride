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

      // FCM HTTP v1 requires an FCM registration token, not a Firebase
      // Installation ID. Keep the server-side token in sync when it rotates.
      _tokenSubscription ??= _messaging!.onTokenRefresh.listen((token) {
        _currentFcmToken = token;
        final user = QuickRideBackend.client.auth.currentUser;
        if (user != null) unawaited(_registerToken(token: token));
      });

      _openedSubscription ??= FirebaseMessaging.onMessageOpenedApp.listen(
        _openedMessages.add,
      );
      _foregroundSubscription ??= FirebaseMessaging.onMessage.listen(
        _foregroundMessages.add,
      );
      _initialMessage = await _messaging!.getInitialMessage().timeout(
        const Duration(seconds: 4),
        onTimeout: () => null,
      );

      _authSubscription ??= QuickRideBackend.client.auth.onAuthStateChange
          .listen((state) {
            final user = state.session?.user;
            if (user != null && state.event == AuthChangeEvent.signedIn) {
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
    } catch (error, stack) {
      debugPrint('Alvzyo Ride push initialization failed: $error\n$stack');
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

  static Future<void> recordMessage(RemoteMessage message) async {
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
      await _registerToken();
    } catch (error) {
      debugPrint('Alvzyo Ride could not request push permission: $error');
    }
  }

  static Future<void> _registerToken({String? token}) async {
    final messaging = _messaging;
    final user = QuickRideBackend.client.auth.currentUser;
    if (messaging == null || user == null) return;
    try {
      final settings = await messaging.getNotificationSettings();
      if (!_allowsNotifications(settings)) return;

      final registrationToken = token ?? await messaging.getToken();
      if (registrationToken == null || registrationToken.isEmpty) return;
      if (QuickRideBackend.client.auth.currentUser?.id != user.id ||
          (token != null && _currentFcmToken != token)) {
        return;
      }
      _currentFcmToken = registrationToken;
      await _saveToken(user.id, registrationToken);
    } catch (error) {
      debugPrint('Alvzyo Ride could not register this device for push: $error');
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
          'app_role': _appRole,
          'platform': platform,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, onConflict: 'token');
        debugPrint(
          'Alvzyo push installation registered for app role: $_appRole',
        );
        return;
      } catch (error) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(seconds: 2));
        } else {
          debugPrint(
            'Alvzyo push installation could not be saved for $_appRole: $error',
          );
        }
      }
    }
  }

  static Future<void> unregisterCurrentDevice() async {
    if (!_initialized || !QuickRideBackend.isInitialized) return;
    final user = QuickRideBackend.client.auth.currentUser;
    if (user == null) return;
    try {
      // ignore: deprecated_member_use
      final token = _currentFcmToken;
      if (token == null) return;
      await QuickRideBackend.client
          .from('device_push_tokens')
          .delete()
          .eq('user_id', user.id)
          .eq('token', token);
      await _messaging?.deleteToken();
      _currentFcmToken = null;
    } catch (error) {
      debugPrint('Alvzyo Ride could not unregister this device: $error');
    }
  }

  static Future<void> dispose() async {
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
