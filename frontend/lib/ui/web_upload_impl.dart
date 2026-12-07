// Real web (package:web) implementation — selected by fuzion_chrome.dart's
// conditional import/export whenever dart.library.js_interop is available (i.e.
// actually running in a browser). See fuzion_web_stub.dart for the
// VM-platform fallback used under `flutter test`.
import 'package:web/web.dart' as html;
import 'dart:js_interop';
import 'package:flutter/material.dart';
import '../../api/client.dart';

String? readLocalStorage(String key) {
  try {
    return html.window.localStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

void writeLocalStorage(String key, String value) {
  try {
    html.window.localStorage.setItem(key, value);
  } catch (_) {}
}

void openExternal(String url) => html.window.open(url, '_blank');

// Opens the browser's native file picker, uploads the chosen file as
// multipart/form-data to `url`, then calls `onDone`. Any failure (including
// the user cancelling the picker) surfaces as a SnackBar instead of throwing
// into the caller — this is meant to be fire-and-forget from a button onTap.
Future<void> pickAndUpload(BuildContext context,
    {required String url,
    required VoidCallback onDone,
    String accept = '*/*',
    Map<String, String>? fields}) async {
  final input = html.HTMLInputElement()
    ..type = 'file'
    ..accept = accept;
  final changed = html.EventStreamProviders.changeEvent.forTarget(input).first;
  input.click();
  await changed;
  final file = input.files?.item(0);
  if (file == null) return;
  final reader = html.FileReader();
  final loaded = html.EventStreamProviders.loadEvent.forTarget(reader).first;
  reader.readAsArrayBuffer(file);
  await loaded;
  try {
    // Pass the browser's detected MIME through — endpoints like the portrait
    // upload validate content-type strictly and would 415 on the multipart
    // default of application/octet-stream.
    await apiUploadFile(url, (reader.result as JSArrayBuffer).toDart.asUint8List(), file.name,
        mimeType: file.type, fields: fields);
    onDone();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Upload failed: $e')));
    }
  }
}
