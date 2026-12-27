import 'dart:async';
import 'firebase_turn.dart';
export 'firebase_turn.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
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
    AssistantIdentity.bind(client);
    return true;
  }

  static Future<void>? _attestation;
  static Future<String?>? _pendingToken;
  static Future<String?> _token() => _pendingToken ??=
      FirebaseAppCheck.instance.getToken().whenComplete(()=>_pendingToken=null);

  static Future<Map<String, dynamic>> ai(Map<String, dynamic> request) async {
    final account = client.auth.currentUser?.id;
    String? token;
    try {
      await (_attestation ??= FirebaseAppCheck.instance.activate(
        providerAndroid: kDebugMode
            ? const AndroidDebugProvider()
            : const AndroidPlayIntegrityProvider(),
      )).timeout(const Duration(seconds: 3));
      token = await _token().timeout(
        const Duration(seconds: 2),
      );
    } on TimeoutException {
      // Keep the in-flight token request for the next call. Server policy still applies.
    } catch (_) {
      _attestation = null;
    }
    Future<Map<String, dynamic>> send(Map<String, dynamic> body) async {
      if (account == null || account != client.auth.currentUser?.id) {
        throw StateError('Session changed');
      }
      final FunctionResponse res;
      try {
        res = await client.functions.invoke(
        'ride-ai',
        body: body,
        headers: {if (token != null) 'X-Firebase-AppCheck': token},
      ).timeout(const Duration(seconds: 22));
      } on FunctionException catch (e) {
        return {'error': switch(e.status) {
          401 => 'Session expired. Sign in again.',
          403 => 'Account access denied. Check your role and active status.',
          413 => 'The request is too long. Shorten your message.',
          _ => 'AI gateway error (${e.status}). Check activity before retrying.',
        }};
      }
      return Map<String, dynamic>.from(res.data as Map);
    }

    final result=await send(request);
    if(account!=client.auth.currentUser?.id) throw StateError('Session changed');
    if(request['action']=='panel')result['deviceToken']=token?.isNotEmpty==true;
    return result;
  }

  static Future<FunctionResponse> invoke(
    String functionName, {
    required Map<String, dynamic> body,
  }) {
    return client.functions.invoke(functionName, body: body);
  }
}
