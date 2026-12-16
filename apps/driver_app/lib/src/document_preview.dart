import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';
import 'package:quick_ride_backend/quick_ride_backend.dart';

Future<Uint8List> downloadDriverDocument(String id) async {
  final db = QuickRideBackend.client;
  final path = await db.rpc('my_driver_document_path', params: {'p_id': id});
  if (path is! String || !path.startsWith('${db.auth.currentUser?.id}/')) {
    throw StateError('Document unavailable');
  }
  return db.storage.from('driver-documents').download(path);
}

class DocumentPreview extends StatefulWidget {
  const DocumentPreview({super.key, required this.title, required this.load});
  final String title;
  final Future<Uint8List> Function() load;

  @override
  State<DocumentPreview> createState() => _DocumentPreviewState();
}

class _DocumentPreviewState extends State<DocumentPreview> {
  Uint8List? image;
  PdfDocument? document;
  PdfController? controller;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      final bytes = await widget.load().timeout(const Duration(seconds: 25));
      if (!mounted) return;
      if (String.fromCharCodes(bytes.take(5)) == '%PDF-') {
        final pdf = await PdfDocument.openData(bytes);
        if (!mounted) {
          await pdf.close();
          return;
        }
        document = pdf;
        controller = PdfController(document: Future.value(pdf));
      } else {
        image = bytes;
      }
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    controller?.dispose();
    document?.close();
    if (image != null) MemoryImage(image!).evict();
    super.dispose();
  }

  Widget _retry() => Center(
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('Unable to preview this document.'),
      FilledButton(onPressed: () {
        setState(() {
          failed = false;
          image = null;
        });
        _open();
      }, child: const Text('Retry')),
    ]),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: failed ? _retry()
        : controller != null ? PdfView(controller: controller!)
        : image != null ? InteractiveViewer(
            maxScale: 5,
            child: Center(child: Image.memory(image!, errorBuilder: (_, error, stack) => _retry())),
          )
        : const Center(child: CircularProgressIndicator()),
  );
}
