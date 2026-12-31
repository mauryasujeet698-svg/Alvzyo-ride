import 'package:quick_ride_backend/account_window.dart';
import 'package:quick_ride_support/quick_ride_support.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_core/quick_ride_core.dart';
import 'package:quick_ride_design_system/quick_ride_design_system.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';

import 'customer_preferences.dart';
import 'src/booking_screen.dart';
import 'src/customer_navigation_bar.dart';
import 'src/home_screen.dart';
import 'src/my_rides_screen.dart';
import 'src/profile_screen.dart';
import 'src/services_screen.dart';
import 'src/support_screen.dart';
import 'src/tracking_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const ProviderScope(child: QuickRideCustomerBootstrap()));
}

class QuickRideCustomerBootstrap extends StatefulWidget {
  const QuickRideCustomerBootstrap({super.key});

  @override
  State<QuickRideCustomerBootstrap> createState() =>
      _QuickRideCustomerBootstrapState();
}

class _QuickRideCustomerBootstrapState
    extends State<QuickRideCustomerBootstrap> {
  bool _ready = false;
  StreamSubscription<dynamic>? _placesAuth;
  StreamSubscription<dynamic>? _openedSubscription;
  StreamSubscription<dynamic>? _foregroundSubscription;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      QuickRideMaps.configure();
      await Future.wait([
        QuickRideCustomerPreferences.load(),
        rootBundle.loadString('assets/places.json').then(QuickRideMaps.loadDirectory).catchError((Object _){}),
      ]);

      final environment = QuickRideEnvironment.fromBuildDefines();
      await QuickRideBackend.initialize(environment);
      if (QuickRideBackend.isInitialized) {
        await QuickRideCustomerPreferences.switchAccount(QuickRideAuth.currentUser?.id,restored:true);
        if(!mounted)return;
        _placesAuth=QuickRideAuth.authStateChanges.listen((_){
          unawaited(QuickRideCustomerPreferences.switchAccount(QuickRideAuth.currentUser?.id));
        });
        QuickRideMaps.googlePlaces=(query,point) async {
          final result=await QuickRideBackend.client.functions.invoke('ride-ai',body:{
            'action':'places','query':query,'lat':point.latitude,'lng':point.longitude,
          }).timeout(const Duration(seconds:10));
          if(result.data['status']!=200) throw StateError('Places unavailable');
          return result.data['places'] as List;
        };
        // Do not hold the first screen open for Firebase/FCM setup.
        unawaited(_initializePushNotifications());
      }
    } catch (error) {
      debugPrint(
        'Alvzyo Ride Customer startup failed (' +
            error.runtimeType.toString() +
            ').',
      );
    } finally {
      if (mounted) setState(() => _ready = true);
    }
  }

  Future<void> _initializePushNotifications() async {
    try {
      await QuickRideNotifications.initialize(appRole: 'customer');
      if (!QuickRideBackend.isInitialized) return;
      QuickRideAuth.beforeSignOutCleanup =
          QuickRideNotifications.unregisterCurrentDevice;
      _openedSubscription = QuickRideNotifications.openedMessages.listen(
        _handleOpenedMessage,
      );
      _foregroundSubscription = QuickRideNotifications.foregroundMessages
          .listen(_handleForegroundMessage);
      final initial = await QuickRideNotifications.consumeInitialMessage()
          .timeout(const Duration(seconds: 3));
      if (initial != null) _handleOpenedMessage(initial);
    } catch (error) {
      debugPrint('Customer push setup deferred (${error.runtimeType}).');
    }
  }

  String? _notificationRoute(dynamic message) {
    final ticket = message.data['ticket_id'];
    if (ticket is String && ticket.isNotEmpty)
      return '/support/request/${Uri.encodeComponent(ticket)}';
    final ride = message.data['ride_id'];
    if (ride is String && ride.isNotEmpty)
      return '/ride/${Uri.encodeComponent(ride)}';
    return null;
  }

  void _handleOpenedMessage(dynamic message) async {
    if(await QuickRideNotifications.accept(message)) unawaited(QuickRideNotifications.recordMessage(message));
    if(!mounted) return;
    final route = _notificationRoute(message);
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => QuickRideCustomerApp.router.push(route),
      );
    }
  }

  void _handleForegroundMessage(dynamic message) async {
    if(!await QuickRideNotifications.accept(message) || !mounted) return;
    unawaited(QuickRideNotifications.recordMessage(message));
    final path=QuickRideCustomerApp.router.routeInformationProvider.value.uri.path;
    if(QuickRideNotifications.alreadyVisible(message.data,path,WidgetsBinding.instance.lifecycleState)) return;
    final notice=message.notification;
    if(notice==null) return;
    final route=_notificationRoute(message);
    QuickRideNotifications.banner(QuickRideCustomerApp.router.routerDelegate.navigatorKey.currentState?.overlay,
      notice.title??'Alvzyo',notice.body??'',route==null?null:()=>QuickRideCustomerApp.router.push(route),ride:message.data['ride_id']);
  }

  @override
  void dispose() {
    _placesAuth?.cancel();
    _openedSubscription?.cancel();
    _foregroundSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return MaterialApp(
        title: 'Alvzyo Ride',
        theme: QuickRideTheme.light(),
        darkTheme: QuickRideTheme.dark(),
        home: const Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 14),
                Text('Starting Alvzyo Ride…'),
              ],
            ),
          ),
        ),
      );
    }
    return const QuickRideCustomerApp();
  }
}

class QuickRideCustomerApp extends StatelessWidget {
  static final messengerKey = GlobalKey<ScaffoldMessengerState>();
  const QuickRideCustomerApp({super.key});

  static final router = GoRouter(
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            CustomerTabShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/',
                builder: (_, __) => const CustomerHomeScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/my-rides',
                builder: (_, __) => const CustomerRidesScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/services',
                builder: (_, __) => const CustomerServicesScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (_, __) => const CustomerProfileScreen(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/book',
        builder: (_, state) {
          final extra = state.extra;
          if (extra is! Map) return const CustomerBookingScreen();
          RidePoint? parsePoint(dynamic value) {
            if (value is! Map) return null;
            final data = Map<String, dynamic>.from(value);
            final longitude = data['longitude'];
            final latitude = data['latitude'];
            final address = data['address'];
            if (longitude is! num || latitude is! num || address is! String) {
              return null;
            }
            return RidePoint(
              longitude: longitude.toDouble(),
              latitude: latitude.toDouble(),
              address: address,
              pincode: data['pincode']?.toString(),
              fixTime: data['fixTime'] as DateTime?,
            );
          }

          return CustomerBookingScreen(
            initialPickup: parsePoint(extra['pickup']),
            initialDestination: parsePoint(extra['destination']),
            initialVehicleCategoryId: (extra['vehicleCategoryId'] as num?)
                ?.toInt(),
            initialVehicleCategoryCode: extra['vehicleCategoryCode']
                ?.toString(),
          );
        },
      ),
      GoRoute(
        path: '/ride/:rideId',
        builder: (_, state) =>
            CustomerRideTrackingScreen(rideId: state.pathParameters['rideId']!),
      ),
      GoRoute(
        path: '/support',
        builder: (_, state) => CustomerSupportScreen(
          initialRideId: state.uri.queryParameters['rideId'],
        ),
      ),
      GoRoute(
        path: '/support/request/:ticketId',
        builder: (_, state) =>
            AlvzyoSupportRequest(id: state.pathParameters['ticketId']!),
      ),
      GoRoute(
        path: '/saved-addresses',
        builder: (_, __) => const CustomerSavedAddressesScreen(),
      ),
      GoRoute(
        path: '/payments',
        builder: (_, __) => const CustomerPaymentsScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, __) => const CustomerSettingsScreen(),
      ),
      GoRoute(
        path: '/notifications',
        builder: (_, __) => const CustomerNotificationsScreen(),
      ),
      GoRoute(
        path: '/privacy-policy',
        builder: (_, __) => const CustomerInformationScreen(page: 'privacy'),
      ),
      GoRoute(
        path: '/terms',
        builder: (_, __) => const CustomerInformationScreen(page: 'terms'),
      ),
      GoRoute(
        path: '/about',
        builder: (_, __) => const CustomerInformationScreen(page: 'about'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
    valueListenable: QuickRideCustomerPreferences.themeMode,
    builder: (context, themeMode, _) => ValueListenableBuilder<Locale>(
      valueListenable: QuickRideCustomerPreferences.locale,
      builder: (context, locale, __) => MaterialApp.router(
        builder:(_,child)=>AccountWindow(signOut:QuickRideAuth.signOut,child:child!),
        scaffoldMessengerKey: messengerKey,
        title: 'Alvzyo Ride',
        theme: QuickRideTheme.light(),
        darkTheme: QuickRideTheme.dark(),
        themeMode: themeMode,
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('hi')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        routerConfig: router,
      ),
    ),
  );
}
