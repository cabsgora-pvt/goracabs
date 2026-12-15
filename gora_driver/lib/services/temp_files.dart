import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:path_provider/path_provider.dart';

/// Files the app leaves on the phone (fix 6).
///
/// Face photos from the camera, picked document photos, voice notes and
/// shared invoices all landed in the app's cache or documents folder and
/// stayed there — a next driver on the same phone, or anyone with the
/// phone, could find a previous driver's face and KYC photos.
class TempFiles {
  TempFiles._();

  /// The app's cache folder. A test replaces it.
  @visibleForTesting
  static Future<Directory> Function() cacheDir = getTemporaryDirectory;

  /// The app's documents folder (ride invoices). A test replaces it.
  @visibleForTesting
  static Future<Directory> Function() documentsDir = getApplicationDocumentsDirectory;

  /// The ride invoices saved by "Download invoice" (ride_invoice.dart).
  static final invoiceName = RegExp(r'^Gora_ride_invoice_.*\.pdf$');

  /// Deletes [file] (a photo already uploaded, or refused). Never throws.
  /// Synchronous inside: one small file, and it is gone before the screen
  /// moves on.
  static Future<void> delete(XFile? file) async {
    final path = file?.path;
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// Sign-out: everything in the cache folder (camera shots, picked photos,
  /// voice notes, shared files) and the saved ride invoices. Never throws.
  static Future<void> wipe() async {
    try {
      final dir = await cacheDir();
      if (await dir.exists()) {
        await for (final e in dir.list(followLinks: false)) {
          try {
            await e.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
    try {
      final docs = await documentsDir();
      if (await docs.exists()) {
        await for (final e in docs.list(followLinks: false)) {
          final name = e.uri.pathSegments.isEmpty ? '' : e.uri.pathSegments.last;
          if (e is File && invoiceName.hasMatch(name)) {
            try {
              await e.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTest() {
    cacheDir = getTemporaryDirectory;
    documentsDir = getApplicationDocumentsDirectory;
  }
}
