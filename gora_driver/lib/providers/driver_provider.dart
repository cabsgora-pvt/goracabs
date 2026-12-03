import 'dart:async';
import 'package:flutter/material.dart';
import '../config/app_config.dart';
import '../services/driver_api_service.dart';
import '../l10n/l10n.dart';
import '../features/wallet/plan_rules.dart';
import '../features/wallet/wallet_sync.dart';

class DriverProvider extends ChangeNotifier {
  Map<String, dynamic>? _data;
  bool _loading = false;
  double? _walletBalance; // null until first fetch
  StreamSubscription<double>? _walletSub;

  /// Every balance the server confirms (a top-up, a withdrawal, a pass paid
  /// from the wallet, a wallet page load) shows on home and Account at once.
  DriverProvider() {
    _walletSub = WalletSync.changes.listen(setWalletBalance);
  }

  @override
  void dispose() {
    _walletSub?.cancel();
    super.dispose();
  }

  /// A balance the server just confirmed.
  void setWalletBalance(double balance) {
    if (_walletBalance == balance) return;
    _walletBalance = balance;
    notifyListeners();
  }

  /// The admin's Captain Pass / commission modes (both on when the server
  /// does not say).
  PlanRules get planRules => PlanRules.fromJson(_data?['planRules']);

  /// Whether this driver's Captain Pass is running (from the profile).
  bool get passActive => passActiveIn(_data);

  /// The profile again, without the loading flag or the wallet (the modes
  /// and the pass may have changed since home loaded it).
  Future<void> refreshProfile() async {
    try {
      final res = await DriverApiService.getProfile();
      final d = res['driver'];
      if (d is Map) {
        _data = Map<String, dynamic>.from(d);
        // planRules sits next to driver on newer servers; keep it with it.
        final top = res['planRules'];
        if (top is Map && _data!['planRules'] == null) _data!['planRules'] = Map<String, dynamic>.from(top);
        notifyListeners();
      }
    } catch (_) {}
  }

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
  /// Registered without a vehicle (Hire a Driver): drives customers' own
  /// cars, so there is no vehicle of their own to show or add.
  bool get driverOnly => _data?['driverOnly'] == true;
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
        final top = res['planRules'];
        if (top is Map && _data!['planRules'] == null) _data!['planRules'] = Map<String, dynamic>.from(top);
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
      // A refused / failed read keeps what was known: it used to read as ₹0
      // ("top up") on home after any wallet error.
      final b = w['balance'];
      if (w['error'] != null || b is! num) return;
      _walletBalance = b.toDouble();
      WalletSync.known(b);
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
