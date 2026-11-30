import 'package:flutter/material.dart';
import '../config/app_config.dart';
import '../services/driver_api_service.dart';
import '../l10n/l10n.dart';

class DriverProvider extends ChangeNotifier {
  Map<String, dynamic>? _data;
  bool _loading = false;
  double? _walletBalance; // null until first fetch

  Map<String, dynamic>? get data => _data;
  bool get loading => _loading;

  // Wallet balance + low-balance flag (drives the home-screen banner).
  double get walletBalance => _walletBalance ?? 0;
  bool get balanceLoaded => _walletBalance != null;
  bool get isLowBalance => balanceLoaded && walletBalance <= 0;
  // Below zero the server stops offering (and accepting) cash rides.
  bool get isWalletNegative => balanceLoaded && walletBalance < 0;

  String get zoneName => (_data?['zoneName'] ?? '').toString();

  /// Account hold from the profile: {kind, reason, message} or null.
  Map<String, dynamic>? get hold {
    final h = _data?['hold'];
    return h is Map ? Map<String, dynamic>.from(h) : null;
  }
  String get holdMessage {
    final h = hold;
    if (h == null) return '';
    final m = (h['message'] ?? '').toString();
    if (m.isNotEmpty) return m;
    final r = (h['reason'] ?? '').toString();
    return r.isNotEmpty
        ? 'Your account is on hold: {r}'.trf({'r': r})
        : 'Your account is on hold. Please contact support.'.tr;
  }

  String get name => _data?['name'] as String? ?? '';
  String get phone => _data?['phone'] as String? ?? '';
  String get email => _data?['email'] as String? ?? '';
  String get state => _data?['state'] as String? ?? '';
  String get profilePicUrl {
    final raw = (_data?['profilePicUrl'] as String? ?? '');
    if (raw.isEmpty) return '';
    // Extract just /uploads/... (or a private /api/files/...) in case the URL
    // was stored with a bad prefix
    final m = RegExp(r'/(?:uploads|api/files)/[^\s?#]+').firstMatch(raw);
    final relative = m != null ? m.group(0)! : raw;
    // Convert to full URL so Image.network / NetworkImage can load it
    return AppConfig.imageUrl(relative);
  }
  String get vehicleNumber => _data?['vehicleRegistrationNumber'] as String? ?? _data?['vehicleNumber'] as String? ?? '';
  String get vehicleModel => _data?['vehicleModel'] as String? ?? '';
  String get vehicleType => _data?['selectedVehicleTypeName'] as String? ?? _data?['vehicleType'] as String? ?? '';
  String get rating => (_data?['rating'] ?? 0).toString();
  String get totalRides => (_data?['totalRides'] ?? 0).toString();
  List<Map<String, dynamic>> get documents {
    final docs = _data?['documents'] as List?;
    if (docs == null) return [];
    return docs.map((d) => Map<String, dynamic>.from(d as Map)).toList();
  }

  Future<void> loadProfile() async {
    final token = await DriverApiService.getToken();
    if (token == null) return;
    _loading = true;
    notifyListeners();
    try {
      final res = await DriverApiService.getProfile();
      if (res['driver'] != null) {
        _data = Map<String, dynamic>.from(res['driver'] as Map);
      }
    } catch (_) {}
    await refreshBalance();
    _loading = false;
    notifyListeners();
  }

  // Fetch the current wallet balance (authoritative source for the banner).
  Future<void> refreshBalance() async {
    try {
      final w = await DriverApiService.getWallet();
      _walletBalance = (w['balance'] as num?)?.toDouble() ?? 0;
      notifyListeners();
    } catch (_) {}
  }

  void setData(Map<String, dynamic> d) {
    _data = Map<String, dynamic>.from(d);
    notifyListeners();
  }

  /// Puts just-saved fields (e.g. activeService) into the loaded profile so
  /// every screen reading it updates at once. Nothing loaded yet → no-op.
  void mergeData(Map<String, dynamic> fields) {
    if (_data == null) return;
    _data = {..._data!, ...fields};
    notifyListeners();
  }

  void clear() { _data = null; notifyListeners(); }
}
