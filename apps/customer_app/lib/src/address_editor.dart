import 'package:flutter/material.dart';
import 'package:quick_ride_maps/quick_ride_maps.dart';
import '../customer_preferences.dart';

class AddressEditor extends StatefulWidget {
  const AddressEditor({super.key, this.original});
  final Map<String, dynamic>? original;

  @override
  State<AddressEditor> createState() => _AddressEditorState();
}

class _AddressEditorState extends State<AddressEditor> {
  static const labels = ['Home', 'Office', 'Gym', 'School/College', 'Other'];
  final search = PlaceSearch();
  final query = TextEditingController();
  late Map<String, dynamic>? place = widget.original;
  late String custom = place?['name']?.toString() ?? '';
  late String label = labels.contains(custom) ? custom : 'Other';
  List<QuickRideSearchResult> results = [];
  bool busy = false;
  bool confirmed = false;
  String? message;

  @override
  void dispose() {
    query.dispose();
    search.cancel();
    super.dispose();
  }

  Future<void> _search() async {
    final term = query.text.trim();
    if (busy || term.length < 2) return;
    setState(() {
      busy = true;
      message = null;
      results = [];
    });
    try {
      final rows = await QuickRideMaps.searchSuggestions(
        query: term, forStorage:true, session: search, proximity: QuickRideMaps.devicePoint,
      );
      results = rows;
      if (rows.isEmpty) message = 'No matches. Try a nearby landmark.';
    } catch (_) {
      message = 'Search unavailable. Please retry.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save() async {
    final name = label == 'Other' ? custom.trim() : label;
    if (name.isEmpty) {
      setState(() => message = 'Enter a label.');
      return;
    }
    setState(() => busy = true);
    try {
      await QuickRideCustomerPreferences.addSavedPlace(
        {...place!, 'name': name}, replacing: widget.original,
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() {
        busy = false;
        message = 'Unable to save this address. Please retry.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.original == null ? 'Add address' : 'Edit address')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      if (busy) const LinearProgressIndicator(),
      if (place == null) ...[
        TextField(
          controller: query, autofocus: true, enabled: !busy,
          textInputAction: TextInputAction.search, onSubmitted: (_) => _search(),
          decoration: InputDecoration(
            labelText: 'Search for a location',
            suffixIcon: IconButton(onPressed: _search, icon: const Icon(Icons.search)),
          ),
        ),
        for (final row in results)
          ListTile(
            title: Text(row.name), subtitle: Text(row.description(QuickRideMaps.devicePoint)),
            onTap: busy ? null : () async {
              setState(()=>busy=true);
              try {
                final selected=await QuickRideMaps.retrieveSuggestion(row);
                if(!mounted) return;
                place = {
                'address': selected.address, 'latitude': selected.point.latitude,
                'longitude': selected.point.longitude, 'postalCode': selected.postalCode,
                'placeId': row.placeId,
              };
                message = null;
              } catch (_) {
                message='Unable to load this location. Tap to retry.';
              } finally {
                if(mounted) setState(()=>busy=false);
              }
            },
          ),
      ] else ...[
        ListTile(
          title: Text(place!['address']),
          subtitle: Text("${place!['latitude']}, ${place!['longitude']}"),
          trailing: IconButton(icon: const Icon(Icons.edit_location_alt_outlined),
            onPressed: busy ? null : () => setState(() {
              confirmed = false;
              place = null;
              message = null;
            })),
        ),
        if (!confirmed)
          FilledButton(onPressed: () => setState(() => confirmed = true), child: const Text('Confirm location'))
        else ...[
          Wrap(spacing: 8, children: [
            for (final item in labels)
              ChoiceChip(label: Text(item), selected: label == item,
                onSelected: busy ? null : (_) => setState(() {
                  label = item;
                  message = null;
                })),
          ]),
          if (label == 'Other')
            TextFormField(initialValue: custom, maxLength: 50,
              decoration: const InputDecoration(labelText: 'Custom label'),
              onChanged: (value) => custom = value),
          FilledButton(onPressed: busy ? null : _save, child: const Text('Save address')),
        ],
      ],
      if (message != null) Text(message!),
    ]),
  );
}
