import 'dart:html' as html;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../api/client.dart';

String? readLocalStorage(String key) {
  try {
    return html.window.localStorage[key];
  } catch (_) {
    return null;
  }
}

void writeLocalStorage(String key, String value) {
  try {
    html.window.localStorage[key] = value;
  } catch (_) {}
}

void openExternal(String url) => html.window.open(url, '_blank');

Future<void> pickAndUpload(BuildContext context,
    {required String url,
    required VoidCallback onDone,
    String accept = '*/*',
    Map<String, String>? fields}) async {
  final input = html.FileUploadInputElement()..accept = accept;
  input.click();
  await input.onChange.first;
  final file = input.files?.first;
  if (file == null) return;
  final reader = html.FileReader()..readAsArrayBuffer(file);
  await reader.onLoad.first;
  try {
    await apiUploadFile(url, reader.result as Uint8List, file.name,
        mimeType: file.type, fields: fields);
    onDone();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Upload failed: $e')));
    }
  }
}
