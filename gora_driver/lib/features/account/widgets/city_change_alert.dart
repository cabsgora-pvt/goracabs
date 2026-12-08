import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

/// The driver's active Captain Pass as the server sends it with their zone
/// (GET /auth/driver/zone `pass`). A pass works only in the city it was
/// bought in, and changing city ends it — no refund.
class CityPass {
  final String planName;
  final int daysLeft;
  /// The city it works in; '' = an older pass that worked everywhere.
  final String zoneId, zoneName;
  const CityPass({required this.planName, required this.daysLeft, this.zoneId = '', this.zoneName = ''});

  /// Moving to [toZoneId] takes the driver back to the pass's own city: it
  /// stays active.
  bool homeIs(String toZoneId) => zoneId.isNotEmpty && zoneId == toZoneId;

  static CityPass? fromJson(Object? j) {
    if (j is! Map) return null;
    final days = j['daysLeft'];
    return CityPass(
      planName: (j['planName'] ?? '').toString(),
      daysLeft: days is num ? days.toInt() : int.tryParse('$days') ?? 0,
      zoneId: (j['zoneId'] ?? '').toString(),
      zoneName: (j['zoneName'] ?? '').toString(),
    );
  }
}

/// What the City Change Alert says for a move from [from] to [to]: the pass
/// (if any) ends, and what the driver needs for bookings in the new city.
/// [passOnly]: the admin allows only Captain Pass drivers (commission mode off).
/// [toZoneId]: the new city's id — back to the pass's own city, it stays.
List<String> cityChangeLines({required String from, required String to, String toZoneId = '', CityPass? pass, bool passOnly = false}) {
  final lines = <String>[];
  if (pass != null && pass.homeIs(toZoneId)) {
    final plan = pass.planName.isNotEmpty ? pass.planName : 'Captain Pass'.tr;
    lines.add('Your {plan} works in {city}. It stays active.'.trf({'plan': plan, 'city': to}));
    lines.add('You will get bookings in {city} after switching.'.trf({'city': to}));
  } else if (pass != null) {
    final home = pass.zoneName.isNotEmpty ? pass.zoneName : from;
    lines.add('Your current plan is valid only for {city}.'.trf({'city': home}));
    lines.add(passOnly
        ? 'To receive bookings in {city}, you need to activate a {city} plan.'.trf({'city': to})
        : 'To ride without commission in {city}, activate a {city} plan. Until then, the normal commission applies.'.trf({'city': to}));
    lines.add('After switching, your {city} plan will expire.'.trf({'city': home}));
    final plan = pass.planName.isNotEmpty ? pass.planName : 'Captain Pass'.tr;
    lines.add(pass.daysLeft == 1
        ? '1 day left on {plan} will be lost. No refund.'.trf({'plan': plan})
        : '{n} days left on {plan} will be lost. No refund.'.trf({'n': pass.daysLeft, 'plan': plan}));
  } else {
    lines.add(passOnly
        ? 'To receive bookings in {city}, you need to activate a {city} plan.'.trf({'city': to})
        : 'You will get bookings in {city} after switching.'.trf({'city': to}));
  }
  return lines;
}

/// "City Change Alert": true when the driver taps Change City.
Future<bool> showCityChangeAlert(
  BuildContext context, {
  required String from,
  required String to,
  String toZoneId = '',
  CityPass? pass,
  bool passOnly = false,
}) async {
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Cap.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (_) => CityChangeAlertSheet(from: from, to: to, toZoneId: toZoneId, pass: pass, passOnly: passOnly),
  );
  return ok == true;
}

class CityChangeAlertSheet extends StatelessWidget {
  final String from, to, toZoneId;
  final CityPass? pass;
  final bool passOnly;
  const CityChangeAlertSheet({super.key, required this.from, required this.to, this.toZoneId = '', this.pass, this.passOnly = false});

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final lines = cityChangeLines(from: from, to: to, toZoneId: toZoneId, pass: pass, passOnly: passOnly);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: mq.size.height * 0.9),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const CapSheetHandle(),
            const SizedBox(height: 14),
            Row(children: [
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(color: Cap.amber.withValues(alpha: 0.16), shape: BoxShape.circle),
                child: const Icon(Icons.warning_amber_rounded, color: Cap.amber, size: 26),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text('City Change Alert'.tr, key: const ValueKey('city_change_title'), style: Cap.title(size: 20))),
            ]),
            const SizedBox(height: 14),
            Flexible(
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Container(
                    decoration: BoxDecoration(
                      color: Cap.tile,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Column(children: [
                      _cityRow('Current City'.tr, from.isNotEmpty ? from : 'Not assigned yet'.tr, Icons.location_city_rounded, const ValueKey('city_change_from')),
                      Container(height: 1, color: Cap.divider),
                      _cityRow('New City'.tr, to, Icons.near_me_rounded, const ValueKey('city_change_to')),
                    ]),
                  ),
                  const SizedBox(height: 14),
                  for (var i = 0; i < lines.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6, right: 10),
                          child: Container(width: 6, height: 6, decoration: BoxDecoration(color: Cap.ink, shape: BoxShape.circle)),
                        ),
                        Expanded(child: Text(lines[i], key: ValueKey('city_change_line_$i'), style: Cap.body(size: 14, weight: FontWeight.w500))),
                      ]),
                    ),
                  const SizedBox(height: 6),
                  Text('Do you want to continue?'.tr, style: Cap.body(size: 15, weight: FontWeight.w800)),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: CapButton(
                  key: const ValueKey('city_change_cancel'),
                  label: 'Cancel'.tr,
                  icon: Icons.close_rounded,
                  tone: CapButtonTone.outline,
                  height: 50,
                  onPressed: () => Navigator.pop(context, false),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: CapButton(
                  key: const ValueKey('city_change_confirm'),
                  label: 'Change City'.tr,
                  icon: Icons.check_rounded,
                  height: 50,
                  onPressed: () => Navigator.pop(context, true),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _cityRow(String label, String city, IconData icon, Key key) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          Icon(icon, size: 20, color: Cap.muted),
          const SizedBox(width: 10),
          Text(label, style: Cap.caption(size: 13)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(city, key: key, textAlign: TextAlign.end, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: Cap.body(size: 15, weight: FontWeight.w800)),
          ),
        ]),
      );
}

/// "You are now in {zone} Zone. Switch?" — pops true for Yes, false for No.
/// The driver must answer (no tap-outside, no back), so the question is not
/// lost for nothing.
class ZoneAskDialog extends StatelessWidget {
  final String zoneName;
  const ZoneAskDialog({super.key, required this.zoneName});

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: AlertDialog(
          key: const ValueKey('zone_ask_dialog'),
          backgroundColor: Cap.surface,
          icon: Icon(Icons.share_location_rounded, color: Cap.accent, size: 38),
          title: Text('You are now in {zone} Zone.'.trf({'zone': zoneName}),
              textAlign: TextAlign.center, style: Cap.title(size: 19)),
          content: Text('Switch your city to {zone}?'.trf({'zone': zoneName}),
              textAlign: TextAlign.center, style: Cap.body(size: 15)),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          actions: [
            Row(children: [
              Expanded(
                child: CapButton(
                  key: const ValueKey('zone_ask_no'),
                  label: 'No'.tr,
                  icon: Icons.close_rounded,
                  tone: CapButtonTone.outline,
                  height: 48,
                  onPressed: () => Navigator.pop(context, false),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: CapButton(
                  key: const ValueKey('zone_ask_yes'),
                  label: 'Yes'.tr,
                  icon: Icons.check_rounded,
                  height: 48,
                  onPressed: () => Navigator.pop(context, true),
                ),
              ),
            ]),
          ],
        ),
      );
}
