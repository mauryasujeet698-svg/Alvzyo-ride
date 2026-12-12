import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

const _listing = String.fromEnvironment('DRIVER_STORE_URL');

Future<void> shareDriver(BuildContext context) async {
  try {
    await SharePlus.instance.share(
      ShareParams(
        subject: 'Alvzyo Driver',
        text: _listing.isEmpty
            ? 'Alvzyo Driver helps drivers manage local ride requests. Ask Alvzyo support for the official Android app.'
            : 'Get Alvzyo Driver from $_listing',
      ),
    );
  } catch (_) {
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sharing is unavailable on this device.')),
      );
  }
}

class DriverVersion extends StatefulWidget {
  const DriverVersion({super.key, required this.updates});
  final bool updates;
  @override
  State<DriverVersion> createState() => _DriverVersionState();
}

class _DriverVersionState extends State<DriverVersion> {
  late final _info = PackageInfo.fromPlatform();
  @override
  Widget build(BuildContext context) => FutureBuilder<PackageInfo>(
    future: _info,
    builder: (context, snapshot) {
      final info = snapshot.data;
      return Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.android),
              title: const Text('Installed version'),
              subtitle: Text(
                info == null
                    ? (snapshot.hasError
                          ? 'Version unavailable'
                          : 'Reading version…')
                    : '${info.version} · Build ${info.buildNumber}',
              ),
            ),
            if (widget.updates)
              if (_listing.isEmpty)
                ListTile(
                  title: const Text('Manual updates'),
                  subtitle: const Text(
                    'This APK is distributed directly. Share the version and build above with support to check for a newer APK.',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/section/support'),
                )
              else
                ListTile(
                  title: const Text('Check the official listing'),
                  onTap: () => launchUrl(Uri.parse(_listing)),
                ),
          ],
        ),
      );
    },
  );
}
