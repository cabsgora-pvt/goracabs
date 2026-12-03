import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../account/pages/captain_pass_page.dart';
import '../plan_rules.dart';

/// The notice for the admin's Captain Pass / commission modes, for any screen
/// (wallet, Captain Pass — and home, if it wants one):
///
///   A. pass on, commission off, no active pass → "Captain Pass needed to go
///      online" with a buy button
///   C. pass off, commission on, an active pass → "paused by Gora —
///      commission will be counted on your rides until it is back"
///   otherwise nothing (an empty box).
///
/// Reads the modes and the pass from [DriverProvider] unless [rules] /
/// [passActive] are given. [onBuyPass] defaults to opening the Captain Pass
/// page; [showBuy] false leaves the button out (on the pass page itself).
class PlanRulesNotice extends StatelessWidget {
  final PlanRules? rules;
  final bool? passActive;
  final VoidCallback? onBuyPass;
  final bool showBuy;
  final EdgeInsetsGeometry padding;
  const PlanRulesNotice({
    super.key,
    this.rules,
    this.passActive,
    this.onBuyPass,
    this.showBuy = true,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    var r = rules;
    var active = passActive;
    if (r == null || active == null) {
      DriverProvider? dp;
      try {
        dp = context.watch<DriverProvider>();
      } catch (_) {}
      r ??= dp?.planRules ?? PlanRules.both;
      active ??= dp?.passActive ?? false;
    }
    final kind = planNoticeFor(r, passActive: active);
    switch (kind) {
      case PlanNotice.none:
        return const SizedBox.shrink();
      case PlanNotice.passNeeded:
        return Padding(
          padding: padding,
          child: _card(
            key: const ValueKey('plan_notice_pass_needed'),
            color: Cap.orange,
            icon: Icons.workspace_premium_rounded,
            title: 'Captain Pass needed to go online'.tr,
            text: 'Gora is giving rides only to Captain Pass drivers right now. Get a pass to go online.'.tr,
            action: showBuy
                ? SizedBox(
                    height: 40,
                    child: FilledButton.icon(
                      key: const ValueKey('plan_notice_buy'),
                      onPressed: onBuyPass ??
                          () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CaptainPassPage())),
                      icon: const Icon(Icons.workspace_premium_rounded, size: 18),
                      label: Text('Get Captain Pass'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
                      style: FilledButton.styleFrom(
                        backgroundColor: Cap.navy,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  )
                : null,
          ),
        );
      case PlanNotice.passPaused:
        return Padding(
          padding: padding,
          child: _card(
            key: const ValueKey('plan_notice_pass_paused'),
            color: Cap.accent,
            icon: Icons.pause_circle_rounded,
            title: 'Captain Pass is paused'.tr,
            text: 'Captain Pass is paused by Gora — commission will be counted on your rides until it is back.'.tr,
          ),
        );
    }
  }

  Widget _card({required Key key, required Color color, required IconData icon, required String title, required String text, Widget? action}) =>
      Container(
        key: key,
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: Cap.body(size: 14.5, weight: FontWeight.w900)),
                const SizedBox(height: 3),
                Text(text, style: Cap.caption(size: 12.8, color: Cap.ink)),
              ]),
            ),
          ]),
          if (action != null) ...[
            const SizedBox(height: 10),
            Align(alignment: Alignment.centerRight, child: action),
          ],
        ]),
      );
}
