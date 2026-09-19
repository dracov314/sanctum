import 'package:flutter/material.dart';

String? readLocalStorage(String key) => null;
void writeLocalStorage(String key, String value) {}
void openExternal(String url) {}

Future<void> pickAndUpload(BuildContext context,
    {required String url,
    required VoidCallback onDone,
    String accept = '*/*',
    Map<String, String>? fields}) async {
  throw UnsupportedError('File picking is only available on web');
}
