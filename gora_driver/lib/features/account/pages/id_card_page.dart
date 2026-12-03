import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../config/app_config.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/token_store.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

/// The driver's Gora Captain ID card (GET /auth/driver/idcard): photo, name,
/// Gora ID, vehicle and plate, zone, joining date, validity and a QR with
/// the Gora ID — shared as an image.
///
/// The card itself is printed-card white in both themes (it is shared as a
/// picture); the page around it follows the theme.
class IdCardPage extends StatefulWidget {
  static const route = '/id-card';
  const IdCardPage({super.key});
  @override
  State<IdCardPage> createState() => _IdCardPageState();
}

/// When the card stops being valid, from the server's `validTill`
/// ('2027-03-31' — the earliest expiry among the driver's documents).
DateTime? idCardValidTill(Map<String, dynamic> d) => DateTime.tryParse('${d['validTill'] ?? ''}');

class _IdCardPageState extends State<IdCardPage> {
  final GlobalKey _cardKey = GlobalKey();
  bool _loading = true, _busy = false;
  String? _error;
  Map<String, dynamic> _d = {};

  // Card colours: fixed, the card is the same picture in light and dark mode.
  static const _navy = Color(0xFF0A3CC8);
  static const _ink = Color(0xFF111111);
  static const _grey = Color(0xFF6B7280);
  static const _orange = Color(0xFFFF7A00);

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final r = await DriverApiService.getIdCard();
      if (r['error'] != null) {
        _error = r['error'].toString();
      } else {
        _d = r;
      }
    } catch (_) {
      _error = 'Could not load your ID card. Check your internet and try again.'.tr;
    }
    if (mounted) setState(() => _loading = false);
  }

  static const _mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  String _fmtDate(DateTime? d) {
    if (d == null) return '—';
    final l = d.toLocal();
    return '${l.day.toString().padLeft(2, '0')} ${_mon[l.month - 1].tr} ${l.year}';
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    try {
      final boundary = _cardKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/gora_captain_id.png');
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      await Share.shareXFiles([XFile(file.path)], text: 'My Gora Captain ID — {id}'.trf({'id': _d['goraId'] ?? ''}));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not share the card. Please try again.'.tr)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('My ID card'.tr),
      backgroundColor: Cap.tile,
      body: _loading
          ? const AppLoader()
          : _error != null
              ? CapEmpty(icon: Icons.badge_outlined, title: _error!,
                  action: CapButton(label: 'Retry'.tr, icon: Icons.refresh_rounded, height: 46, onPressed: _load))
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(children: [
                    RepaintBoundary(key: _cardKey, child: _card()),
                    const SizedBox(height: 12),
                    Text('Show this card if a rider, an official or Gora staff asks for your ID.'.tr,
                        textAlign: TextAlign.center, style: Cap.caption(size: 12.5)),
                    const SizedBox(height: 18),
                    CapButton(
                      key: const ValueKey('id_share'),
                      label: _busy ? 'Preparing...'.tr : 'Share ID card'.tr,
                      icon: Icons.ios_share_rounded,
                      loading: _busy,
                      onPressed: _share,
                    ),
                  ]),
                ),
    );
  }

  Widget _card() {
    final pic = (_d['profilePicUrl'] ?? '').toString();
    final picUrl = pic.isEmpty ? '' : AppConfig.imageUrl(pic);
    final goraId = (_d['goraId'] ?? '—').toString();
    final name = (_d['name'] ?? '').toString();
    final vehicle = [(_d['vehicleModel'] ?? '').toString(), (_d['vehicleType'] ?? '').toString()]
        .where((s) => s.trim().isNotEmpty).join(' · ');
    final plate = (_d['vehicleNumber'] ?? '').toString();
    // Hire a Driver (registered without a vehicle): their service instead of
    // empty vehicle rows.
    var driverOnly = _d['driverOnly'] == true;
    if (!driverOnly) {
      try {
        driverOnly = Provider.of<DriverProvider>(context, listen: false).driverOnly;
      } catch (_) {} // no profile provider above (a test)
    }
    final zone = ((_d['zone'] ?? '').toString().isNotEmpty ? _d['zone'] : _d['city'] ?? '').toString();
    final validTill = idCardValidTill(_d);
    final expired = validTill != null && validTill.isBefore(DateTime.now());
    final approved = _d['approved'] == true || _d['status'] == 'approved';
    final (badge, badgeColor) = !approved
        ? ('NOT APPROVED'.tr, const Color(0xFFE53935))
        : expired
            ? ('DOCUMENTS EXPIRED'.tr, const Color(0xFFE53935))
            : ('VERIFIED CAPTAIN'.tr, const Color(0xFF16A34A));

    return Container(
      key: const ValueKey('id_card'),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.16), blurRadius: 18, offset: const Offset(0, 8))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        // Header band
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: const BoxDecoration(gradient: Cap.heroGradient),
          child: Row(children: [
            Container(
              width: 40, height: 40,
              decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
              padding: const EdgeInsets.all(5),
              child: Image.asset('assets/images/logo.png', fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Icon(Icons.local_taxi_rounded, color: _navy)),
            ),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              const Text.rich(TextSpan(children: [
                TextSpan(text: 'GORA ', style: TextStyle(color: _orange, fontWeight: FontWeight.w900, fontSize: 18, letterSpacing: 0.5)),
                TextSpan(text: 'CAPTAIN', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18, letterSpacing: 0.5)),
              ])),
              Text('DRIVER IDENTITY CARD'.tr, style: const TextStyle(color: Colors.white70, fontSize: 9, letterSpacing: 1.4, fontWeight: FontWeight.w700)),
            ])),
            const Icon(Icons.verified_user_rounded, color: Colors.white, size: 26),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Photo
            Container(
              width: 86, height: 106,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: const Color(0xFFF3F4F6),
                border: Border.all(color: _navy.withValues(alpha: 0.25), width: 2),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: picUrl.isEmpty
                    ? const Icon(Icons.person_rounded, size: 46, color: _grey)
                    : Image.network(picUrl, headers: imageHeadersFor(picUrl), fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Icon(Icons.person_rounded, size: 46, color: _grey)),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name.isEmpty ? 'Captain'.tr : name.toUpperCase(), key: const ValueKey('id_name'),
                  maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: _ink, height: 1.15)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: badgeColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                child: Text(badge, key: const ValueKey('id_badge'),
                    style: TextStyle(color: badgeColor, fontSize: 9.5, fontWeight: FontWeight.w900, letterSpacing: 0.6)),
              ),
              const SizedBox(height: 10),
              const Text('GORA ID', style: TextStyle(fontSize: 9, color: _grey, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(goraId, key: const ValueKey('id_gora_id'),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: _navy, letterSpacing: 0.6)),
              ),
            ])),
          ]),
        ),
        Container(height: 1, color: const Color(0xFFE5E7EB), margin: const EdgeInsets.symmetric(horizontal: 16)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(children: [
              if (driverOnly)
                _row(Icons.person_pin_rounded, 'Service'.tr, 'Hire a Driver'.tr, key: const ValueKey('id_driver_only'))
              else ...[
                _row(Icons.directions_car_rounded, 'Vehicle'.tr, vehicle),
                _row(Icons.pin_rounded, 'Number plate'.tr, plate.toUpperCase(), plate: true),
              ],
              _row(Icons.location_on_rounded, 'Zone'.tr, zone),
              _row(Icons.calendar_month_rounded, 'Joined'.tr, _fmtDate(DateTime.tryParse('${_d['joiningDate'] ?? ''}'))),
              _row(Icons.event_available_rounded, 'Valid till'.tr,
                  validTill == null ? 'While documents are valid'.tr : _fmtDate(validTill),
                  color: expired ? const Color(0xFFE53935) : null, key: const ValueKey('id_valid')),
            ])),
            const SizedBox(width: 10),
            Column(children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(border: Border.all(color: _navy.withValues(alpha: 0.3)), borderRadius: BorderRadius.circular(8)),
                child: QrImageView(data: goraId, size: 78, padding: EdgeInsets.zero),
              ),
              const SizedBox(height: 4),
              Text('SCAN TO VERIFY'.tr, style: const TextStyle(fontSize: 8, color: _grey, fontWeight: FontWeight.w800)),
            ]),
          ]),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          color: const Color(0xFF06217A),
          child: Row(children: [
            const Icon(Icons.call_rounded, color: Colors.white70, size: 14),
            const SizedBox(width: 6),
            Expanded(child: Text((_d['mobile'] ?? '').toString().isEmpty ? 'goracabs.com' : '+91 ${_d['mobile']}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700))),
            const Text('goracabs.com', style: TextStyle(color: Colors.white70, fontSize: 10.5, fontWeight: FontWeight.w600)),
          ]),
        ),
      ]),
    );
  }

  Widget _row(IconData ic, String label, String val, {bool plate = false, Color? color, Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Icon(ic, size: 15, color: _navy),
          const SizedBox(width: 6),
          SizedBox(width: 78, child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5, color: _grey, fontWeight: FontWeight.w700))),
          Expanded(
            child: plate && val.isNotEmpty
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(color: const Color(0xFFFFFDF2), borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: _ink, width: 1.2)),
                      child: Text(val, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: _ink, letterSpacing: 0.8)),
                    ),
                  )
                : Text(val.isEmpty ? '—' : val, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: color ?? _ink)),
          ),
        ]),
      );
}
