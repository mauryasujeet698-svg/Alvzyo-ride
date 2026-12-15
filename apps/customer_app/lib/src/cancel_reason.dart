import 'package:flutter/material.dart';

Future<String?> chooseCancellationReason(
  BuildContext context, {
  required bool started,
  String? stage,
}) {
  final reasons = started
      ? const [
          'Safety concern',
          'Emergency',
          'Serious driver issue',
          'Wrong route or serious trip issue',
          'I need to stop the trip',
        ]
      : <String>[
          'Changed my plans',
          'Booked by mistake',
          'Pickup location is incorrect',
          'Destination is incorrect',
          if(stage!='arrived') 'Waiting too long for a driver',
          if(stage=='arrived') 'Cannot locate driver',
          'Fare is higher than expected',
          'Other reason',
        ];
  String? selectedReason;
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        scrollable: true,
        title: Text(
          started ? 'Stop and cancel this trip?' : 'Cancel this ride?',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                started
                    ? 'The travelled portion may be charged. Select your reason.'
                    : 'Please select a reason for cancelling.',
              ),
            ),
            const SizedBox(height: 8),
            RadioGroup<String>(
              groupValue: selectedReason,
              onChanged: (value) =>
                  setDialogState(() => selectedReason = value),
              child: Column(
                children: [
                  for (final reason in reasons)
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: reason,
                      title: Text(reason),
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Keep ride'),
          ),
          FilledButton(
            onPressed: selectedReason == null
                ? null
                : () => Navigator.of(dialogContext).pop(selectedReason),
            child: const Text('Confirm cancellation'),
          ),
        ],
      ),
    ),
  );
}
