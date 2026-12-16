import 'package:flutter/material.dart';

class DriverPhoneDialog extends StatefulWidget {
  const DriverPhoneDialog({super.key, required this.current, required this.save});
  final String current;
  final Future<void> Function(String) save;

  @override
  State<DriverPhoneDialog> createState() => _DriverPhoneDialogState();
}

class _DriverPhoneDialogState extends State<DriverPhoneDialog> {
  late String digits = widget.current.replaceFirst(RegExp(r'^\+91'), '');
  bool saving = false;
  String? error;

  Future<void> _submit() async {
    if (saving) return;
    if (!RegExp(r'^[0-9]{10}$').hasMatch(digits)) {
      setState(() => error = 'Enter exactly 10 digits.');
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.save(digits);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          error = 'Unable to save. Check your connection and retry.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Contact phone'),
      content: TextFormField(
        autofocus: true,
        enabled: !saving,
        initialValue: digits,
        keyboardType: TextInputType.phone,
        decoration: InputDecoration(
          labelText: '10-digit mobile number',
          prefixText: '+91 ',
          errorText: error,
          errorMaxLines: 3,
        ),
        onChanged: (text) => digits = text,
      ),
      actions: [
        TextButton(onPressed: saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: saving ? null : _submit, child: Text(saving ? 'Saving…' : 'Save')),
      ],
    ),
  );
}
