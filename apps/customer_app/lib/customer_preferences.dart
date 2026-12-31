import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class QuickRideCustomerPreferences {
  QuickRideCustomerPreferences._();

  static final ValueNotifier<ThemeMode> themeMode = ValueNotifier<ThemeMode>(
    ThemeMode.system,
  );
  static final ValueNotifier<Locale> locale = ValueNotifier<Locale>(
    const Locale('en'),
  );
  static final ValueNotifier<List<Map<String, dynamic>>> recentPlaces =
      ValueNotifier<List<Map<String, dynamic>>>(const []);
  static final ValueNotifier<List<Map<String, dynamic>>> savedPlaces =
      ValueNotifier<List<Map<String, dynamic>>>(const []);

  static String _scope='guest';
  static String _storage(String name)=>'customer_${name}_places_$_scope';
  static Future<void> switchAccount(String? uid,{bool restored=false}) async {
    final next=uid??'guest';
    if(!restored && next==_scope)return;
    _scope=next;
    recentPlaces.value=const [];
    savedPlaces.value=const [];
    final prefs=await SharedPreferences.getInstance();
    if(_scope!=next)return;
    // Only a session restored on upgrade may claim legacy device-wide entries.
    final firstRun=restored && prefs.getBool('places_scoped_v1')!=true;
    if(firstRun)await prefs.setBool('places_scoped_v1',true);
    if(firstRun && uid!=null){
      for(final kind in ['saved','recent']){
        final legacy='customer_${kind}_places';
        final data=prefs.getStringList(legacy);
        if(data==null || _scope!=next)continue;
        final dst=_storage(kind);
        if(!prefs.containsKey(dst) && await prefs.setStringList(dst,data)) await prefs.remove(legacy);
      }
    }
    if(_scope==next)await load();
  }
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final theme = prefs.getString('customer_theme_mode');
    themeMode.value = ThemeMode.values.firstWhere(
      (value) => value.name == theme,
      orElse: () => ThemeMode.system,
    );
    locale.value = Locale(
      prefs.getString('customer_language_code') == 'hi' ? 'hi' : 'en',
    );
    savedPlaces.value =
        (prefs.getStringList(_storage('saved')) ?? const [])
            .map((value) {
              try {
                final decoded = jsonDecode(value);
                return decoded is Map
                    ? Map<String, dynamic>.from(decoded)
                    : <String, dynamic>{};
              } catch (_) {
                return <String, dynamic>{};
              }
            })
            .where(
              (place) =>
                  place['name'] is String &&
                  place['address'] is String &&
                  place['latitude'] is num &&
                  place['longitude'] is num,
            )
            .take(20)
            .toList(growable: false);
    final seen = <String>{};
    recentPlaces.value =
        (prefs.getStringList(_storage('recent')) ?? const [])
            .map((value) {
              try {
                final decoded = jsonDecode(value);
                return decoded is Map
                    ? Map<String, dynamic>.from(decoded)
                    : <String, dynamic>{};
              } catch (_) {
                return <String, dynamic>{};
              }
            })
            .where(
              (place) =>
                  place['name'] is String &&
                  place['address'] is String &&
                  place['latitude'] is num &&
                  place['longitude'] is num,
            )
            .where((place) => seen.add(_key(place)))
            .take(3)
            .toList(growable: false);
  }

  static String _key(Map<String, dynamic> place) => [
    'latitude',
    'longitude',
  ].map((axis) => (place[axis] as num).toStringAsFixed(5)).join(',');

  static Future<void> addRecentPlace(Map<String, dynamic> place) async {
    final key = _key(place);
    final updated = [
      place,
      ...recentPlaces.value.where((item) => _key(item) != key),
    ].take(3).toList(growable: false);
    recentPlaces.value = updated;
    final dst=_storage('recent');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      dst,
      updated.map(jsonEncode).toList(growable: false),
    );
  }

  static Future<void> addSavedPlace(Map<String, dynamic> place, {Map<String, dynamic>? replacing}) async {
    final key = '${place['latitude']},${place['longitude']}';
    final updated = [
      place,
      ...savedPlaces.value.where(
        (item) => item != replacing && '${item['latitude']},${item['longitude']}' != key,
      ),
    ].take(20).toList(growable: false);
    final dst=_storage('saved');
    final prefs = await SharedPreferences.getInstance();
    final stored = await prefs.setStringList(
      dst,
      updated.map(jsonEncode).toList(growable: false),
    );
    if (!stored) throw StateError('Storage unavailable');
    if(dst==_storage('saved')) savedPlaces.value = updated;
  }

  static Future<void> removeSavedPlace(Map<String, dynamic> place) async {
    final key = '${place['latitude']},${place['longitude']}';
    final updated = savedPlaces.value
        .where((item) => '${item['latitude']},${item['longitude']}' != key)
        .toList(growable: false);
    savedPlaces.value = updated;
    final dst=_storage('saved');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      dst,
      updated.map(jsonEncode).toList(growable: false),
    );
  }

  static Future<void> erasePlaces(String uid) async {
    if (_scope==uid) {savedPlaces.value=const [];recentPlaces.value=const [];}
    final prefs=await SharedPreferences.getInstance();
    for(final kind in ['recent','saved']){
      await prefs.remove('customer_${kind}_places_$uid');
    }
  }

  static Future<void> clearRecentPlaces() async {
    recentPlaces.value = const [];
    final dst=_storage('recent');
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(dst);
  }

  static Future<void> setThemeMode(ThemeMode value) async {
    themeMode.value = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('customer_theme_mode', value.name);
  }

  static Future<void> setLanguage(String value) async {
    final code = value == 'hi' ? 'hi' : 'en';
    locale.value = Locale(code);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('customer_language_code', code);
  }
}
