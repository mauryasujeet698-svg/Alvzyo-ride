import 'package:quick_ride_core/quick_ride_core.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class QuickRideBackend {
  QuickRideBackend._();

  static SupabaseClient? _client;
  static bool get isInitialized => _client != null;

  static SupabaseClient get client {
    final value = _client;
    if (value == null) {
      throw StateError('Alvzyo Ride backend is not configured.');
    }
    return value;
  }

  static Future<bool> initialize(QuickRideEnvironment environment) async {
    if (_client != null) return true;
    if (!environment.supabaseConfigured) return false;
    await Supabase.initialize(
      url: environment.supabaseUrl,
      publishableKey: environment.supabasePublishableKey,
      authOptions: const FlutterAuthClientOptions(
        authFlowType: AuthFlowType.pkce,
      ),
    );
    _client = Supabase.instance.client;
    return true;
  }

  static Future<FunctionResponse> invoke(
    String functionName, {
    required Map<String, dynamic> body,
  }) {
    const token = String.fromEnvironment('MAPBOX_ACCESS_TOKEN');
    return client.functions.invoke(
      functionName,
      body: body,
      headers:
          token.startsWith('pk.') &&
              ((functionName == 'ride-booking' &&
                      ['quote', 'book'].contains(body['action'])) ||
                  (functionName == 'driver-ride-actions' &&
                      body['action'] == 'set_online'))
          ? {'x-mapbox-public': token}
          : null,
    );
  }
}
