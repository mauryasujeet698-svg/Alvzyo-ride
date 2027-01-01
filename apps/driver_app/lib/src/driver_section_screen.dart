import 'offer_tones.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:quick_ride_backend/account_window.dart';
import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FileOptions;
import 'driver_strings.dart';
import 'ride_details.dart';
import 'document_preview.dart';
import 'driver_phone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'driver_history.dart';
import 'driver_distribution.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:quick_ride_notifications/quick_ride_notifications.dart';
import 'package:go_router/go_router.dart';
import 'package:quick_ride_auth/quick_ride_auth.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';
import 'driver_bottom_navigation.dart';
import 'driver_theme.dart';

class DriverSectionScreen extends StatefulWidget {
  const DriverSectionScreen({super.key, required this.section});
  final String section;

  @override
  State<DriverSectionScreen> createState() => _DriverSectionScreenState();
}

class _DriverSectionScreenState extends State<DriverSectionScreen> {
  late Future<dynamic> _data;
  late final AppLifecycleListener _lifecycleListener;
  bool _signInBusy = false;
  ThemeMode _themeMode = DriverThemeController.mode.value;
  bool _notificationsBusy = false;
  bool _deletingAccount = false;
  String _notificationStatus = 'Not checked';
  String _locationStatus = 'Not checked';

  static const _copy = <String, ({String title, String intro, List<String> details})>{
    'rides': (
      title: 'My rides',
      intro: 'Review your recent and active driver trips.',
      details: [
        'Active trips',
        'Completed trips',
        'Ride status and fare history',
      ],
    ),
    'earnings': (
      title: 'Earnings',
      intro: 'Review completed-trip earnings and settlement information.',
      details: [
        'Completed ride earnings',
        'Payment and settlement records',
        'Recent earnings summary',
      ],
    ),
    'documents': (
      title: 'Documents',
      intro: 'Manage the verification documents required before going online.',
      details: [
        'Driving licence',
        'Vehicle registration certificate',
        'Vehicle insurance',
      ],
    ),
    'profile': (
      title: 'Driver profile',
      intro:
          'Your driver and vehicle details are used for verification and ride operations.',
      details: ['Driver verification status', 'Registered vehicle details'],
    ),
    'settings': (
      title: 'Settings',
      intro: 'Manage the preferences used by Alvzyo Driver.',
      details: [
        'Notification and sound preferences',
        'Location permission and GPS',
        'Account security and sign-out',
      ],
    ),
    'details': (
      title: 'My Details',
      intro: 'Your registered driver and vehicle information.',
      details: [],
    ),
    'privacy': (
      title: 'Privacy policy',
      intro:
          'Alvzyo processes driver information to provide and protect driver services.',
      details: [
        'Account and vehicle details are used for driver onboarding and identity verification.',
        'Location is shared while online and during active trips. When you open the driver dashboard while offline or switch to offline, a single foreground GPS fix can be used to match nearby offers for up to 15 minutes.',
        'Google Gemini may process AI messages and relevant ride context. You can report replies in chat. To delete your account, use Settings. You can restore it within 48 hours by signing back in.',
        'Driver documents are stored for verification and reviewed by authorized operations staff.',
        'Ride, fare and settlement records are used for trip history and operational accounting.',
        'Push notification tokens are used for ride offers and account alerts.',
        'Map services process location and route requests to provide maps and directions.',
        'Access to driver records is controlled by authenticated account roles and database policies.',
      ],
    ),
    'terms': (
      title: 'Terms and conditions',
      intro:
          'These terms describe the basic conditions for using Alvzyo Driver.',
      details: [
        '1. Account ownership and permitted use: The Alvzyo Driver app may only be used by the person whose identity and driver account have been verified. You must not lend, rent, transfer or share your account with another person. Every ride accepted through your account is your responsibility.',
        '2. Accurate documents and profile: Keep your name, contact details, driving licence, vehicle registration certificate, insurance, permits and vehicle information accurate and up to date. Inform Alvzyo when a document expires, is suspended or changes. False, altered or expired documents may result in suspension.',
        '3. Customer privacy: We share only the information necessary to complete a ride, such as your relevant driver and vehicle details and the pickup or trip information needed by the customer. You must keep customer names, phone numbers, addresses, live locations and trip details confidential and must not copy, sell, publish or use them outside the ride.',
        '4. Availability and location: Go online only when you are ready to accept rides, legally permitted and fit to drive. Keep location permission and a reliable network enabled while online and during an active trip. Alvzyo may use your location for service-area checks, dispatch, navigation, safety and customer tracking.',
        '5. Safe and lawful driving: Follow all applicable traffic rules, speed limits and local laws. Keep the vehicle clean, safe and roadworthy, and carry the documents required by law. Never drive under the influence of alcohol, drugs or any substance that affects safe driving.',
        '6. Ride requests and customer information: Review the pickup, destination, vehicle type and fare information before accepting a request. Do not ask customers to pay an undisclosed amount or move a booking outside the app. Use customer information only to fulfil the assigned ride.',
        'Confirm the pickup PIN only after reaching the pickup point and meeting the customer. Never start a trip without successful verification.',
        'Review the pickup, destination and displayed fare before accepting. Do not request an off-app fare or payment that conflicts with the displayed trip terms.',
        'Cancel only when necessary and select an accurate reason so the customer receives a clear status update.',
        'Use SOS/safety controls during an active ride. The app does not replace emergency services; call 112 directly when immediate help is required.',
        'Fares, commissions, subscriptions and settlements follow the active commercial terms configured for your service area.',
        'Alvzyo may restrict access when verification, safety, legal or account-security requirements are not met.',
      ],
    ),
    'notifications': (title: 'Notifications', intro: '', details: <String>[]),
    'updates': (
      title: 'App Updates',
      intro: 'Alvzyo Driver for Android',
      details: <String>[],
    ),
    'about': (
      title: 'About Alvzyo Driver',
      intro:
          'Alvzyo Driver connects approved drivers with local customers and keeps trip details, earnings and support in one place.',
      details: [
        'Go online in any active area that supports your vehicle with GPS and internet enabled. Choose Go offline when you stop taking requests. Closing the app can leave you online.',
        'After about 55 minutes without interaction you may see a reminder. At about 60 minutes you go offline unless a ride is active. GPS updates alone do not extend availability.',
        'Review the pickup, destination and fare before accepting. Several drivers may see the same request. Wait for confirmation before driving to the pickup.',
        'Stop safely to use the app. Confirm the pickup PIN with the customer, follow traffic rules and update each trip stage only when it happens.',
        'Protect customer details. Use Help & Support for fare, trip or account issues. In an emergency, contact local emergency services first.',
      ],
    ),
  };

  StreamSubscription<dynamic>? _auth;
  String? _account;
  @override
  void initState() {
    super.initState();
    if (QuickRideBackend.isInitialized) {
      _account = QuickRideAuth.currentUser?.id;
      _auth = QuickRideAuth.authStateChanges.listen((_) {
        final id = QuickRideAuth.currentUser?.id;
        if (!mounted || _account == id) return;
        setState(() {
          _cache.clear();
          _account = id;
          _data = _load();
        });
      });
    }
    _data = _load();
    DriverThemeController.mode.addListener(_syncThemeMode);
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        if (widget.section == 'settings') _refreshPermissionStatus();
      },
    );
    if (widget.section == 'settings') _refreshPermissionStatus();
  }

  void _syncThemeMode() {
    if (mounted) setState(() => _themeMode = DriverThemeController.mode.value);
  }

  @override
  void didUpdateWidget(covariant DriverSectionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section != widget.section) {
      _data = _load();
      if (widget.section == 'settings') _refreshPermissionStatus();
    }
  }

  @override
  void dispose() {
    _auth?.cancel();
    _lifecycleListener.dispose();
    DriverThemeController.mode.removeListener(_syncThemeMode);
    super.dispose();
  }

  Future<void> _refreshPermissionStatus() async {
    try {
      final status = await QuickRideNotifications.getPermissionStatus();
      if (mounted && !_notificationsBusy) {
        setState(() => _notificationStatus = _formatNotificationStatus(status));
      }
    } catch (_) {
      if (mounted && !_notificationsBusy) {
        setState(() => _notificationStatus = 'Unavailable');
      }
    }

    try {
      final permission = await Geolocator.checkPermission();
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (mounted) {
        setState(
          () => _locationStatus = enabled ? permission.name : 'GPS disabled',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _locationStatus = 'Unavailable');
    }
  }

  String _formatNotificationStatus(String? status) => switch (status) {
    'authorized' => 'Allowed on this device',
    'provisional' => 'Delivered quietly on this device',
    'denied' => 'Off. Allow notifications in device app settings.',
    'notDetermined' => 'Permission has not been requested',
    _ => 'Unavailable',
  };

  Future<void> _enableNotifications() async {
    if (_notificationsBusy) return;
    setState(() => _notificationsBusy = true);
    try {
      final status = await QuickRideNotifications.requestPermission();
      if (mounted) {
        setState(() => _notificationStatus = _formatNotificationStatus(status));
      }
    } catch (_) {
      if (mounted)
        setState(() => _notificationStatus = 'Permission request failed');
    } finally {
      if (mounted) setState(() => _notificationsBusy = false);
    }
  }

  Future<void> _openAppSettings() async {
    await Geolocator.openAppSettings();
  }

  Future<void> _editPhone(String phone) async {
    final uid = _account;
    if (uid == null) return;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DriverPhoneDialog(
        current: phone,
        save: (digits) async {
          if (uid != QuickRideAuth.currentUser?.id) throw StateError('Signed out');
          await QuickRideBackend.client.rpc(
            'set_driver_contact', params: {'p_digits': digits},
          ).timeout(const Duration(seconds: 15));
        },
      ),
    );
    if (mounted && uid == _account && saved == true) {
      setState(() => _data = _load(force: true));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Contact phone saved')),
      );
    }
  }

  Future<void> _requestVehicle(String? current) async {
    final db=QuickRideBackend.client;
    final uid=_account;
    if(uid==null) return;
    final values=<String,String>{};
    final files=<String,String>{};
    int? category;
    DateTime? expiry;
    bool busy=false;
    String? error;
    try{
      final rows=await db.from('vehicle_categories').select('id,name').eq('is_active',true).order('id');
      if(!mounted) return;
      final sent=await showDialog<bool>(context:context,barrierDismissible:false,builder:(dialog)=>StatefulBuilder(builder:(context,update){
        Future<void> run(Future<void> Function() action) async {
          if(busy) return;
          update((){busy=true;error=null;});
          try{await action();}catch(_){error='Check your details, upload size and connection, then retry.';}
          finally{if(context.mounted) update(()=>busy=false);}
        }
        return AlertDialog(scrollable:true,title:const Text('Request vehicle change'),
          content:Column(mainAxisSize:MainAxisSize.min,children:[
            Text('Current vehicle · $current. This stays active until Admin approval.'),
            DropdownButton<int>(isExpanded:true,value:category,hint:const Text('New category'),
              items:[for(final row in rows) if(row['name']!=current) DropdownMenuItem<int>(value:row['id'],child:Text(row['name']))],
              onChanged:busy?null:(value)=>update(()=>category=value)),
            for(final field in ['registration','make','model','colour'])
              TextField(enabled:!busy,decoration:InputDecoration(labelText:field),onChanged:(v)=>values[field]=v.trim()),
            TextButton(onPressed:busy?null:()async{
              final date=await showDatePicker(context:context,firstDate:DateTime.now().add(const Duration(days:1)),lastDate:DateTime.now().add(const Duration(days:7300)));
              if(context.mounted && date!=null) update(()=>expiry=date);
            },child:Text(expiry==null?'Insurance expiry':expiry.toString().split(' ').first)),
            const Text('PDF, JPG or PNG · up to 5 MB each'),
            for(final key in ['vehicle_rc','insurance'])
              TextButton.icon(icon:Icon(files.containsKey(key)?Icons.check:Icons.upload_file),
                label:Text(key=='vehicle_rc'?'New registration certificate':'New insurance'),
                onPressed:busy?null:()=>run(()async{
                  final f=await FilePicker.pickFile(type:FileType.custom,allowedExtensions:const ['pdf','jpg','jpeg','png']);
                  if(f==null) return;
                  final size=f.lengthSync()??await f.length();
                  if(size==null || size<1 || size>5242880) throw StateError('Size');
                  final ext=f.extension?.toLowerCase();
                  final path='$uid/changes/$key/${DateTime.now().microsecondsSinceEpoch}.$ext';
                  await db.storage.from('driver-documents').uploadBinary(path,await f.readAsBytes(),
                    fileOptions:FileOptions(contentType:ext=='pdf'?'application/pdf':ext=='png'?'image/png':'image/jpeg'));
                  files[key]=path;
                })),
            if(busy) const LinearProgressIndicator(),
            if(error!=null) Text(error!),
          ]),actions:[
            TextButton(onPressed:busy?null:()=>Navigator.pop(dialog),child:const Text('Cancel')),
            FilledButton(onPressed:busy || category==null || expiry==null || files.length!=2?null:()=>run(()async{
              if(values.length!=4 || values.values.any((v)=>v.isEmpty)) throw StateError('Missing details');
              await db.rpc('request_vehicle_change',params:{...values,'category':category,'files':files,'insurance_until':expiry.toString().split(' ').first});
              if(dialog.mounted) Navigator.pop(dialog,true);
            }),child:const Text('Submit for review'))
          ]);
      }));
      if(mounted && sent==true){
        setState(()=>_data=_load(force:true));
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Pending Admin Review')));
      }
    }catch(_){
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Vehicle options unavailable. Retry shortly.')));
    }
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete your Alvzyo Driver account?'),
        content: const Text(
          'Both Driver and Customer access will pause now. Sign in and choose Restore account within 48 hours to cancel. After that, deletion starts automatically without approval. Required trip, transaction and safety records may be retained.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete Account'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingAccount = true);
    try {
      final result=await accountWindow('request');
      if(result['state']!='pending')throw StateError('Account unavailable');
      _cache.clear();
      await QuickRideAuth.signOut();
      if (mounted) context.go('/');
    } catch (error) {
      if (mounted) {
        final details = error.toString().replaceFirst('Exception: ', '');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              details.contains('ACTIVE_RIDE_EXISTS') ? 'Finish or cancel your pending ride before deleting your account.' : 'Unable to close this account. Check your connection or contact support.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  Future<void> _signIn() async {
    if (!QuickRideBackend.isInitialized || _signInBusy) return;
    setState(() => _signInBusy = true);
    try {
      await QuickRideAuth.signInWithGoogle(
        redirectTo: 'com.alvzyo.ride.driver://login-callback',
      );
    } catch (error) {
      if (mounted) {
        final safeDetails = QuickRideAuth.signInError(error);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(safeDetails)),
        );
      }
    } finally {
      if (mounted) setState(() => _signInBusy = false);
    }
  }

  static final _pending=<(String,String),Future<dynamic>>{};
  static StreamSubscription<dynamic>? _cacheSession;
  static final _cache=<(String,String),(DateTime,dynamic)>{};
  (String,String) get _key=>(_account??'',widget.section);
  dynamic get _cached=>_account==null?null:_cache[_key]?.$2;
  Future<dynamic> _load({bool force=false}) async {
    final key=_key;
    if(_account==null || !const ['details','documents','profile','rides','earnings'].contains(widget.section)) return _fetch();
    _cacheSession??=QuickRideAuth.authStateChanges.listen((_){
      final id=QuickRideAuth.currentUser?.id;
      _cache.removeWhere((k,_)=>k.$1!=id);
      _pending.removeWhere((k,_)=>k.$1!=id);
    });
    if(force && widget.section=='details') _cache.remove((_account!,'profile'));
    final entry=_cache[key];
    final ttl=const ['rides','earnings'].contains(widget.section)?const Duration(seconds:20):const Duration(minutes:3);
    if(!force && entry!=null && DateTime.now().difference(entry.$1)<ttl) return entry.$2;
    if(!force && _pending.containsKey(key)) return _pending[key]!;
    final fetch=_pending[key]=_fetch();
    try {
      final value=await fetch;
      if(identical(fetch,_pending[key]) && QuickRideAuth.currentUser?.id==key.$1) _cache[key]=(DateTime.now(),value);
      return value;
    } finally {
      if(identical(fetch,_pending[key])) _pending.remove(key);
    }
  }
  Future<dynamic> _fetch() async {
    if (!QuickRideBackend.isInitialized || QuickRideAuth.currentUser == null) {
      return null;
    }
    final user = QuickRideAuth.currentUser!;
    switch (widget.section) {
      case 'rides':
        return QuickRideBackend.client
            .from('rides')
            .select('id,status,estimated_fare,final_fare,created_at')
            .eq('driver_id', user.id)
            .order('created_at', ascending: false)
            .limit(50);
      case 'profile':
      case 'details':
        final profile = QuickRideBackend.client
            .rpc('my_driver_profile')
            .maybeSingle();
        if (widget.section == 'profile') {
          return {
            'profile': await profile,
            'nickname': (await SharedPreferences.getInstance()).getString(
              'nickname_${user.id}',
            ),
          };
        }
        final parts=await (
          profile,
          QuickRideBackend.invoke('driver-ride-actions',body:const {'action':'get_my_driver_details'}),
          QuickRideBackend.client.from('driver_change_requests')
            .select('status,proposed,created_at').eq('driver_id',user.id)
            .order('created_at',ascending:false).limit(1).maybeSingle(),
          SharedPreferences.getInstance()
        ).wait;
        return {'profile':parts.$1,'driver':parts.$2.data['driver'],'request':parts.$3,
          'nickname':parts.$4.getString('nickname_${user.id}')};
      case 'documents':
        final response = await QuickRideBackend.invoke(
          'driver-ride-actions',
          body: const {'action': 'list_documents'},
        );
        return response.data;
      case 'earnings':
        final response = await QuickRideBackend.invoke(
          'driver-ride-actions',
          body: const {'action': 'get_earnings'},
        );
        return response.data;
      default:
        return null;
    }
  }

  Future<void> _edit(Map<String, String> fields, {bool local = false}) async {
    final account = _account;
    final changes = <String, String>{};
    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(local ? 'Preferred name' : 'Request verified changes'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in fields.entries)
                TextFormField(
                  initialValue: e.value,
                  maxLength: 80,
                  decoration: InputDecoration(
                    labelText: e.key.replaceAll('_', ' '),
                  ),
                  onChanged: (value) {
                    if (value.trim() != e.value) {
                      changes[e.key] = value.trim();
                    } else {
                      changes.remove(e.key);
                    }
                  },
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(local ? 'Save' : 'Submit for review'),
          ),
        ],
      ),
    );
    if (!mounted ||
        submitted != true ||
        account != _account ||
        account == null ||
        changes.isEmpty)
      return;
    try {
      if (changes.values.any((v) => v.isEmpty)) throw StateError('Empty field');
      if (local) {
        await (await SharedPreferences.getInstance()).setString(
          'nickname_$account',
          changes['nickname']!,
        );
      } else {
        await QuickRideBackend.client.rpc(
          'request_driver_change',
          params: {'p_fields': changes},
        );
      }
      if (mounted) setState(() => _data = _load(force:true));
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not save. Check the fields and any pending request.',
            ),
          ),
        );
    }
  }

  String _money(dynamic value) {
    final number = value is num
        ? value.toDouble()
        : double.tryParse(value?.toString() ?? '');
    return number == null ? '—' : '₹' + number.toStringAsFixed(2);
  }

  Widget _liveContent(dynamic value) {
    switch (widget.section) {
      case 'rides':
        final rows = value is List ? value : const [];
        if (rows.isEmpty)
          return const Text('No rides found for this account yet.');
        return Column(
          children: rows.map((raw) {
            final row = Map<String, dynamic>.from(raw as Map);
            final id = row['id'].toString();
            return Card(
              child: ListTile(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => RideDetails(rideId: id)),
                ),
                leading: const Icon(Icons.route_outlined),
                title: Text(
                  'Ride ' + id.substring(0, id.length < 8 ? id.length : 8),
                ),
                subtitle: Text(row['status'].toString().replaceAll('_', ' ')),
                trailing: Text(
                  row['status'] == 'cancelled' && row['final_fare'] == null
                      ? '—'
                      : _money(row['final_fare'] ?? row['estimated_fare']),
                ),
              ),
            );
          }).toList(),
        );
      case 'profile':
      case 'details':
        final data = value as Map? ?? const {};
        final profile = data['profile'] as Map? ?? const {};
        final row = data['driver'] as Map? ?? const {};
        final user = QuickRideAuth.currentUser;
        final name =
            (profile['full_name'] ??
                    user?.userMetadata?['full_name'] ??
                    'Driver partner')
                .toString()
                .trim();
        final verification = (row['verification_status'] ?? 'Not submitted')
            .toString()
            .replaceAll('_', ' ');
        if (widget.section == 'details') {
          final request = data['request'] as Map?;
          final phone = profile['phone_e164']?.toString() ?? '';
          final fields = <String, String>{
            'full_name': profile['full_name'] ?? '',
            for (final k in [
              'vehicle_registration',
              'vehicle_make',
              'vehicle_model',
              'vehicle_color',
            ])
              k: row[k]?.toString() ?? '',
          };
          return Card(
            child: Column(
              children: [
                if (row.isNotEmpty && verification != 'suspended')
                  ListTile(
                    leading: const Icon(Icons.phone_outlined),
                    title: Text(phone.isEmpty ? 'Add phone number' : 'Change phone number'),
                    subtitle: Text(phone.isEmpty ? 'No Admin approval needed' : phone),
                    trailing: const Icon(Icons.edit_outlined),
                    onTap: () => _editPhone(phone),
                  ),
                ListTile(
                  title: const Text('Preferred name on this device'),
                  subtitle: Text(data['nickname'] ?? name),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _edit({
                    'nickname': data['nickname'] ?? name,
                  }, local: true),
                ),
                if (verification != 'approved')
                  const ListTile(
                    title: Text('Name and vehicle changes'),
                    subtitle: Text('Change requests become available after driver approval.'),
                  ),
                if (request != null)
                  ListTile(
                    leading: const Icon(Icons.fact_check_outlined),
                    title: Text("Last change · ${request['status']}"),
                    subtitle: Text(
                      (request['proposed'] as Map).entries.where((e)=>e.key!='files')
                          .map(
                            (e) =>
                                "${e.key.toString().replaceAll('_', ' ')} · ${e.value}",
                          )
                          .join('\n'),
                    ),
                  ),
                if(verification=='approved')
                  ListTile(title:const Text('Request vehicle or category change'),
                    subtitle: const Text('Submit registration and insurance for Admin review.'),
                    trailing: const Icon(Icons.directions_car_outlined),
                    enabled:request?['status']!='pending',
                    onTap:()=>_requestVehicle(row['vehicle_category_name'])),
                if (verification == 'approved')
                  ListTile(
                    title: const Text('Request name or vehicle detail edits'),
                    subtitle: const Text(
                      'Changes require Admin review. Your existing details stay active until approval.',
                    ),
                    enabled: request?['status'] != 'pending',
                    trailing: const Icon(Icons.edit_outlined),
                    onTap: () => _edit(fields),
                  ),
                for (final (label, detail) in <(String, Object?)>[
                  ('Full name', name),
                  ('Email', user?.email),
                  ('Verification status', verification),
                  ('Vehicle category', row['vehicle_category_name']),
                  (
                    'Vehicle model',
                    [
                      row['vehicle_make'],
                      row['vehicle_model'],
                    ].nonNulls.join(' '),
                  ),
                  ('Registration number', row['vehicle_registration']),
                  ('Vehicle colour', row['vehicle_color']),
                ])
                  ListTile(
                    title: Text(context.tr(label)),
                    subtitle: Text(
                      detail?.toString().trim().isNotEmpty == true
                          ? detail.toString()
                          : 'Not available',
                    ),
                  ),
              ],
            ),
          );
        }
        final avatar = Uri.tryParse(profile['avatar_url']?.toString() ?? '');
        return Column(
          children: [
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  foregroundImage: avatar?.scheme == 'https'
                      ? NetworkImage(avatar.toString())
                      : null,
                  child: Text(name.isEmpty ? 'D' : name[0].toUpperCase()),
                ),
                title: Text(data['nickname'] ?? name),
                subtitle: Text(user?.email ?? 'Driver partner'),
              ),
            ),
            for (final (icon, title, description, route) in [
              (
                Icons.badge_outlined,
                'My Details',
                'Identity, vehicle and change requests',
                'details',
              ),
              (
                Icons.description_outlined,
                'Documents',
                'View submissions and review status',
                'documents',
              ),
              (
                Icons.notifications_outlined,
                'Notifications',
                'Ride offers, messages and support',
                'notifications',
              ),
              (
                Icons.settings_outlined,
                'Settings',
                'Appearance, language, support and account',
                'settings',
              ),
              (
                Icons.info_outline,
                'About Alvzyo Driver',
                'How it works and installed version',
                'about',
              ),
              (
                Icons.share_outlined,
                'Share App',
                'Invite another driver',
                'share',
              ),
              (
                Icons.system_update_outlined,
                'App Updates',
                'Version and installation options',
                'updates',
              ),
            ])
              Card(
                margin: const EdgeInsets.symmetric(vertical: 6),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  leading: CircleAvatar(child: Icon(icon)),
                  title: Text(
                    context.tr(title),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(description),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    if (route == 'share') {
                      await shareDriver(context);
                      return;
                    }
                    await context.push('/section/$route');
                    if (mounted && route == 'details' && _cached==null)
                      setState(() => _data = _load(force:true));
                  },
                ),
              ),
          ],
        );
      case 'documents':
        final data = value is Map
            ? Map<String, dynamic>.from(value)
            : <String, dynamic>{};
        final docs = data['documents'] as List<dynamic>? ?? [];
        if (docs.isEmpty)
          return const Text('No driver documents have been uploaded yet.');
        return Column(
          children: docs.map((raw) {
            final row = Map<String, dynamic>.from(raw as Map);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(
                  row['document_type'].toString().replaceAll('_', ' '),
                ),
                subtitle: Text(
                  [
                    (row['verification_status'] ?? 'pending')
                        .toString()
                        .replaceAll('_', ' '),
                    if (row['document_number_last4'] != null)
                      'Ending ${row['document_number_last4']}',
                    if (row['expires_at'] != null)
                      'Expires ${row['expires_at']}',
                    if (row['review_note'] != null)
                      row['review_note'].toString(),
                  ].join('\n'),
                ),
                trailing: const Icon(Icons.visibility_outlined),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => DocumentPreview(
                    title: row['document_type'].toString().replaceAll('_', ' '),
                    load: () => downloadDriverDocument(row['id'].toString()),
                  )),
                ),
              ),
            );
          }).toList(),
        );
      case 'earnings':
        final data = value is Map
            ? Map<String, dynamic>.from(value)
            : <String, dynamic>{};
        final totals = data['totals'] as Map<String, dynamic>? ?? {};
        final inr = totals['INR'] as Map<String, dynamic>? ?? {};
        return Card(
          child: Column(
            children: [
              ListTile(
                title: const Text('Completed rides'),
                trailing: Text((data['completed_ride_count'] ?? 0).toString()),
              ),
              ListTile(
                title: const Text('Total earnings'),
                trailing: Text(
                  _money(inr['after_commission'] ?? inr['gross_fare']),
                ),
              ),
              ListTile(
                onTap: () => context.go('/section/rides'),
                title: Text(context.tr('Recent rides')),
                trailing: Text(
                  (data['recent_window_ride_count'] ?? 0).toString(),
                ),
              ),
            ],
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _settingsContent() => ListView(
    physics: const AlwaysScrollableScrollPhysics(),
    padding: const EdgeInsets.all(18),
    children: [
      Text(
        context.tr('App preferences'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 10),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: DropdownButtonFormField<ThemeMode>(
            initialValue: _themeMode,
            decoration: InputDecoration(
              labelText: context.tr('App theme'),
              border: InputBorder.none,
            ),
            items: const [
              DropdownMenuItem(
                value: ThemeMode.system,
                child: Text('System default'),
              ),
              DropdownMenuItem(value: ThemeMode.light, child: Text('Light')),
              DropdownMenuItem(value: ThemeMode.dark, child: Text('Dark')),
            ],
            onChanged: (value) async {
              if (value == null) return;
              setState(() => _themeMode = value);
              await DriverThemeController.set(value);
            },
          ),
        ),
      ),
      const SizedBox(height: 18),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: DropdownButtonFormField<String>(
            initialValue: DriverThemeController.language.value,
            decoration: InputDecoration(
              labelText: context.tr('Language'),
              border: InputBorder.none,
            ),
            items: const [
              DropdownMenuItem(value: 'en', child: Text('English')),
              DropdownMenuItem(value: 'hi', child: Text('हिन्दी')),
            ],
            onChanged: (value) {
              if (value != null) DriverThemeController.setLanguage(value);
            },
          ),
        ),
      ),
      if (QuickRideAuth.currentUser?.id case final String uid)
        OfferToneSetting(key:ValueKey(uid),uid:uid),
      const SizedBox(height: 12),
      Text(
        context.tr('Permissions'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: Text(context.tr('Push notifications')),
              subtitle: ValueListenableBuilder(
                valueListenable: QuickRideNotifications.registration,
                builder: (_, value, _) => Text('$_notificationStatus · $value'),
              ),
              trailing: _notificationsBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(
                      onPressed: _enableNotifications,
                      child: Text(context.tr('Enable')),
                    ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.location_on_outlined),
              title: Text(context.tr('Location and GPS')),
              subtitle: Text(_locationStatus),
            ),
            ListTile(
              leading: const Icon(Icons.settings_applications_outlined),
              title: Text(context.tr('Open device app settings')),
              onTap: _openAppSettings,
            ),
            ListTile(
              leading: const Icon(Icons.my_location_outlined),
              title: const Text('Open GPS settings'),
              onTap: Geolocator.openLocationSettings,
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      Text('Account security', style: Theme.of(context).textTheme.titleLarge),
      Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.logout_rounded),
              title: const Text('Log out'),
              onTap: () async {
                final confirm=await showDialog<bool>(context:context,builder:(dialog)=>AlertDialog(
                  title:const Text('Log out of Alvzyo?'),actions:[
                    TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const Text('Cancel')),
                    FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const Text('Log out'))]));
                if(confirm!=true || !mounted) return;
                _cache.clear();
                await QuickRideAuth.signOut();
                if (mounted) context.go('/');
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(
                Icons.delete_forever_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                'Delete account',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              subtitle: const Text(
                'Recover your account within 48 hours',
              ),
              trailing: _deletingAccount
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _deletingAccount ? null : _deleteAccount,
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      Text(
        context.tr('Information'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      for (final (icon, label, route) in [
        (Icons.privacy_tip_outlined, 'Privacy policy', 'privacy'),
        (Icons.article_outlined, 'Terms and conditions', 'terms'),

        (Icons.support_agent_outlined, 'Help and support', 'support'),
        (Icons.system_update_outlined, 'App Updates', 'updates'),
      ])
        Card(
          child: ListTile(
            leading: Icon(icon),
            title: Text(context.tr(label)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/section/$route'),
          ),
        ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.share_outlined),
          title: Text(context.tr('Share App')),
          onTap: () => shareDriver(context),
        ),
      ),
      const SizedBox(height: 18),
      const Center(
        child: Text(
          'Alvzyo Driver',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      const Center(child: Text('Driver partner app')),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final page = _copy[widget.section] ?? _copy['about']!;
    final signedIn =
        QuickRideBackend.isInitialized && QuickRideAuth.currentUser != null;
    final needsData = const {
      'rides',
      'earnings',
      'documents',
      'profile',
      'details',
    }.contains(widget.section);
    final selectedTab = switch (widget.section) {
      'rides' => 1,
      'earnings' => 2,
      'profile' => 3,
      _ => 3,
    };
    return Scaffold(
      bottomNavigationBar: DriverBottomNavigationBar(currentIndex: selectedTab),
      appBar: AppBar(title: Text(context.tr(page.title))),
      body: widget.section == 'notifications'
          ? (signedIn
                ? DriverHistory(key: ValueKey(_account))
                : const Center(child: Text('Sign in to view notifications.')))
          : RefreshIndicator(
              notificationPredicate: (notification) =>
                  notification.depth == 0 &&
                  (widget.section == 'settings' || (signedIn && needsData)),
              onRefresh: () async {
                if (widget.section == 'settings') {
                  await _refreshPermissionStatus();
                  return;
                }
                setState(() => _data = _load(force:true));
                try {
                  await _data;
                } catch (_) {
                  /* FutureBuilder presents the error. */
                }
              },
              child: widget.section == 'settings'
                  ? _settingsContent()
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(18),
                      children: [
                        if (widget.section != 'profile') ...[
                          Text(
                            context.tr(page.intro),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (needsData && signedIn)
                          FutureBuilder<dynamic>(
                            key:ValueKey(_key),
                            future: _data,
                            initialData:_cached,
                            builder: (context, snapshot) {
                              if (!snapshot.hasData && snapshot.connectionState ==
                                  ConnectionState.waiting) {
                                return const Center(
                                  child: Padding(
                                    padding: EdgeInsets.all(20),
                                    child: CircularProgressIndicator(),
                                  ),
                                );
                              }
                              if (snapshot.hasError) {
                                if (widget.section == 'profile')
                                  return _liveContent(null);
                                return Card(
                                  child: ListTile(
                                    dense: true,
                                    leading: Icon(
                                      Icons.cloud_off_outlined,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                    title: const Text(
                                      'This section could not be loaded',
                                    ),
                                    subtitle: const Text(
                                      'Your other app sections are still available. Check your connection and pull down to retry.',
                                    ),
                                  ),
                                );
                              }
                              return _liveContent(snapshot.data);
                            },
                          )
                        else if (needsData)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                'Preview mode · Sign in to view your private ' +
                                    page.title.toLowerCase() +
                                    ' information.',
                              ),
                            ),
                          ),
                        if (!needsData ||
                            !signedIn ||
                            widget.section == 'settings' ||
                            widget.section == 'support' ||
                            widget.section == 'privacy' ||
                            widget.section == 'about') ...[
                          if(widget.section=='privacy'&&const String.fromEnvironment('PRIVACY_POLICY_URL').startsWith('https://'))
                            TextButton(onPressed:()=>launchUrl(Uri.parse(const String.fromEnvironment('PRIVACY_POLICY_URL')),mode:LaunchMode.externalApplication),child:const Text('Full privacy policy')),
                          ...page.details.map(
                            (detail) => Padding(
                              padding: const EdgeInsets.only(bottom: 13),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (widget.section == 'privacy' ||
                                      widget.section == 'about')
                                    SizedBox(
                                      width: 26,
                                      child: Text(
                                        '${page.details.indexOf(detail) + 1}.',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                            ),
                                      ),
                                    ),
                                  const SizedBox(width: 10),
                                  Expanded(child: Text(detail)),
                                ],
                              ),
                            ),
                          ),
                        ],
                        if (widget.section == 'updates' ||
                            widget.section == 'about')
                          DriverVersion(updates: widget.section == 'updates'),
                        if (!signedIn &&
                            needsData &&
                            widget.section != "profile")
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: FilledButton.icon(
                              onPressed:
                                  QuickRideBackend.isInitialized && !_signInBusy
                                  ? _signIn
                                  : null,
                              icon: _signInBusy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.login_rounded),
                              label: Text(
                                _signInBusy
                                    ? 'Signing in…'
                                    : 'Sign in with Google',
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
    );
  }
}
