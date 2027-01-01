import 'src/offer_tones.dart';
import 'package:quick_ride_backend/account_window.dart';
import 'src/driver_strings.dart';
import 'package:quick_ride_support/quick_ride_support.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_core/quick_ride_core.dart';
import 'package:quick_ride_design_system/quick_ride_design_system.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';

import 'src/home_screen.dart';
import 'src/navigation_screen.dart';
import 'src/offer_screen.dart';
import 'src/driver_section_screen.dart';
import 'src/driver_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: QuickRideDriverBootstrap()));
}

class QuickRideDriverBootstrap extends StatefulWidget {
  const QuickRideDriverBootstrap({super.key});

  @override
  State<QuickRideDriverBootstrap> createState() =>
      _QuickRideDriverBootstrapState();
}

class _QuickRideDriverBootstrapState extends State<QuickRideDriverBootstrap> {
  bool _ready = false;
  String? _startupError;
  StreamSubscription<dynamic>? _openedSubscription;
  StreamSubscription<dynamic>? _foregroundSubscription;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    unawaited(DriverThemeController.restore());
    try {
      QuickRideMaps.configure();
      final environment = QuickRideEnvironment.fromBuildDefines();
      await QuickRideBackend.initialize(environment);
      if (QuickRideBackend.isInitialized) {
        // FCM setup is optional and must not delay the driver's ride screen.
        unawaited(_initializePushNotifications());
      }
    } catch (error) {
      debugPrint(
        'Alvzyo Driver startup failed (' + error.runtimeType.toString() + ').',
      );
      _startupError = 'Connection unavailable. Preview mode is active.';
    } finally {
      if (mounted) setState(() => _ready = true);
    }
  }

  Future<void> _initializePushNotifications() async {
    try {
      await QuickRideNotifications.initialize(appRole: 'driver');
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
      debugPrint('Driver push setup deferred (${error.runtimeType}).');
    }
  }

  void _openMessage(dynamic message) {
    final data = message.data;
    final ticket = data['ticket_id'];
    if (ticket is String && ticket.isNotEmpty) {
      QuickRideDriverApp.router.push(
        '/support/request/${Uri.encodeComponent(ticket)}',
      );
      return;
    }
    final offerId = data['offer_id'];
    if (data['type'] == 'ride_offer' &&
        offerId is String &&
        offerId.isNotEmpty) {
      QuickRideDriverApp.router.go('/offer/${Uri.encodeComponent(offerId)}');
      return;
    }
    if (data['type'] == 'ride_chain_offer') {
      // Keep the current navigation route untouched; the offer is also
      // available in the Driver home "Next rides" section.
      return;
    }
    if (data['type'] == 'ride_cancelled') {
      QuickRideDriverApp.router.go('/');
      return;
    }
    final rideId = data['ride_id'];
    if (rideId is String && rideId.isNotEmpty) {
      QuickRideDriverApp.router.go(
        '/ride/${Uri.encodeComponent(rideId)}/navigation',
      );
    }
  }

  void _offerSound(Map data,{bool opened=false}){
    final type=data['type'];
    if(type!='ride_offer'&&type!='ride_chain_offer')return;
    final id=data[type=='ride_offer'?'offer_id':'chain_offer_id'];
    if(id is String && id.isNotEmpty && (opened||data['online_offer']=='true')){
      unawaited(OfferTones.alert(id,data['expires_at'],opened:opened));
    }
  }

  void _handleOpenedMessage(dynamic message) async {
    _offerSound(message.data,opened:true);
    if(await QuickRideNotifications.accept(message)) unawaited(QuickRideNotifications.recordMessage(message));
    if(!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _openMessage(message));
  }

  void _handleForegroundMessage(dynamic message) async {
    if(!await QuickRideNotifications.accept(message) || !mounted) return;
    _offerSound(message.data);
    unawaited(QuickRideNotifications.recordMessage(message));
    final path=QuickRideDriverApp.router.routeInformationProvider.value.uri.path;
    if(QuickRideNotifications.alreadyVisible(message.data,path,WidgetsBinding.instance.lifecycleState)) return;
    final notice=message.notification;
    if(notice==null) return;
    
    QuickRideNotifications.banner(QuickRideDriverApp.router.routerDelegate.navigatorKey.currentState?.overlay,
      notice.title??'Alvzyo',notice.body??'',()=>_openMessage(message),ride:message.data['ride_id']);
  }

  @override
  void dispose() {
    _openedSubscription?.cancel();
    _foregroundSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return MaterialApp(
        title: 'Alvzyo Driver',
        theme: QuickRideTheme.light(),
        darkTheme: QuickRideTheme.dark(),
        home: const Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 14),
                Text('Starting Alvzyo Driver…'),
              ],
            ),
          ),
        ),
      );
    }
    if (_startupError != null && !QuickRideBackend.isInitialized) {
      debugPrint('Driver app continues in preview mode: $_startupError');
    }
    return const QuickRideDriverApp();
  }
}

class QuickRideDriverApp extends StatelessWidget {
  static final messengerKey = GlobalKey<ScaffoldMessengerState>();
  const QuickRideDriverApp({super.key});

  static final router = GoRouter(
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (_, state, shell) => shell,
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/',
                builder: (_, state) => DriverHomeScreen(
                  suppressAutoRestore:
                      state.uri.queryParameters['rideControls'] == '1',
                ),
              ),
            ],
          ),
          for (final section in ['rides', 'earnings', 'profile'])
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/section/$section',
                  builder: (_, state) => DriverSectionScreen(section: section),
                ),
              ],
            ),
        ],
      ),
      GoRoute(
        path: '/support/request/:ticketId',
        builder: (_, state) =>
            AlvzyoSupportRequest(id: state.pathParameters['ticketId']!),
      ),
      GoRoute(
        path: '/section/:section',
        builder: (_, state) {
          final section = state.pathParameters['section'] ?? 'profile';
          if (section == 'support')
            return const AlvzyoSupportCentre(role: 'driver');
          return DriverSectionScreen(section: section);
        },
      ),
      GoRoute(
        path: '/offer/:offerId',
        builder: (_, state) =>
            DriverOfferScreen(offerId: state.pathParameters['offerId']!),
      ),
      GoRoute(
        path: '/ride/:rideId/navigation',
        builder: (_, state) =>
            DriverRideNavigationScreen(rideId: state.pathParameters['rideId']!),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
    valueListenable: DriverThemeController.mode,
    builder: (context, mode, _) => MaterialApp.router(
      builder: (_, child) => DriverLanguage(
        child: Listener(
          onPointerDown: (_) => _driverInteraction(),
          child: AccountWindow(signOut:QuickRideAuth.signOut,child:child!),
        ),
      ),
      scaffoldMessengerKey: messengerKey,
      title: 'Alvzyo Driver',
      theme: QuickRideTheme.light(),
      darkTheme: QuickRideTheme.dark(),
      themeMode: mode,
      routerConfig: router,
    ),
  );
}

DateTime? _lastInteraction;
Future<void> _driverInteraction() async {
  if (!QuickRideBackend.isInitialized || QuickRideAuth.currentUser == null)
    return;
  final now = DateTime.now();
  if (_lastInteraction != null &&
      now.difference(_lastInteraction!) < const Duration(seconds: 15))
    return;
  _lastInteraction = now;
  try {
    await QuickRideBackend.client.rpc('record_driver_interaction');
  } catch (error) {
    debugPrint('Driver activity update failed (${error.runtimeType}).');
  }
}
