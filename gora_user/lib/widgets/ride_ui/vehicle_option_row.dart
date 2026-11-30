import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import 'ride_tokens.dart';

/// "High demand · 1.5×" for a fare estimate's surgeMultiplier above 1, else
/// null (1, missing or not a number: no surge). The fare already includes it.
String? surgeLabel(dynamic multiplier) {
  if (multiplier is! num || !multiplier.isFinite || multiplier <= 1) return null;
  var m = multiplier.toStringAsFixed(2);
  m = m.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return 'High demand · {m}×'.trf({'m': m});
}

/// The small "High demand · 1.5×" chip on a vehicle row (see [surgeLabel]).
class SurgeChip extends StatelessWidget {
  final String label;
  const SurgeChip(this.label, {super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFFFFB86B) : const Color(0xFFB45309);
    return Container(
      key: const ValueKey('surge-chip'),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: fg.withValues(alpha: 0.35)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.trending_up_rounded, size: 12, color: fg),
        const SizedBox(width: 3),
        Flexible(
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
        ),
      ]),
    );
  }
}

/// Vehicle image for a row: a network image when the admin uploaded one, else
/// the bundled asset, else an icon — the same fallback chain every booking
/// screen already used.
class VehicleThumb extends StatelessWidget {
  final String? networkUrl;
  final String? asset;
  final IconData fallbackIcon;
  final double size;
  const VehicleThumb({
    super.key,
    this.networkUrl,
    this.asset,
    this.fallbackIcon = Icons.directions_car,
    this.size = 56,
  });

  @override
  Widget build(BuildContext context) {
    Widget icon() => Icon(fallbackIcon, color: RideUi.accent(context), size: size * 0.5);
    Widget img;
    if (networkUrl != null && networkUrl!.isNotEmpty) {
      img = Image.network(networkUrl!, width: size, height: size, fit: BoxFit.contain,
          errorBuilder: (_, _, _) => icon());
    } else if (asset != null && asset!.isNotEmpty) {
      img = Image.asset(asset!, width: size, height: size, fit: BoxFit.contain,
          errorBuilder: (_, _, _) => icon());
    } else {
      img = icon();
    }
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Center(child: img)),
    );
  }
}

/// One option in a "Choose a ride" list (Uber style):
///
///   [image]  Name  👤4            ₹144
///            3 min away · Drop 9:42 AM
///
/// The selected row gets a 2px navy border on a light background. Everything
/// shown is passed in by the caller — this widget never computes a price.
class VehicleOptionRow extends StatelessWidget {
  final Widget leading;
  final String name;
  final String? seats;
  final String? subtitle;
  final String? tagline;
  final String? price;
  final String? priceCaption;
  final bool selected;
  final bool unavailable;
  final VoidCallback? onTap;
  final Widget? badge;
  /// Extra content inside the row's border, under the main line — e.g. a
  /// service's own fare breakdown.
  final Widget? footer;
  /// The fare estimate's surgeMultiplier for this vehicle: above 1 shows a
  /// "High demand · 1.5×" chip; 1 or null shows nothing.
  final num? surgeMultiplier;

  const VehicleOptionRow({
    super.key,
    required this.leading,
    required this.name,
    this.seats,
    this.subtitle,
    this.tagline,
    this.price,
    this.priceCaption,
    this.selected = false,
    this.unavailable = false,
    this.onTap,
    this.badge,
    this.footer,
    this.surgeMultiplier,
  });

  @override
  Widget build(BuildContext context) {
    final accent = RideUi.accent(context);
    final surge = surgeLabel(surgeMultiplier);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? accent.withValues(alpha: 0.06) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(RideUi.radius),
          side: BorderSide(
            color: selected ? accent : Colors.transparent,
            width: 2,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(RideUi.radius),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [Row(children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Flexible(
                      child: Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: RideUi.body(context, size: 15.5, weight: FontWeight.w800)),
                    ),
                    if (seats != null && seats!.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.person, size: 13, color: RideUi.muted(context)),
                      Text(seats!, style: RideUi.caption(context, size: 12).copyWith(fontWeight: FontWeight.w700)),
                    ],
                    if (badge != null) ...[const SizedBox(width: 6), badge!],
                  ]),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: unavailable
                            ? RideUi.caption(context, size: 12.5).copyWith(fontStyle: FontStyle.italic)
                            : RideUi.body(context, size: 12.5, weight: FontWeight.w500)),
                  ],
                  if (tagline != null && tagline!.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(tagline!, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 11.5)),
                  ],
                  if (surge != null) ...[
                    const SizedBox(height: 4),
                    SurgeChip(surge),
                  ],
                ]),
              ),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
                if (price != null)
                  Text(price!,
                      style: RideUi.body(context, size: 16, weight: FontWeight.w800)
                          .copyWith(color: unavailable ? RideUi.muted(context) : null)),
                if (priceCaption != null && priceCaption!.isNotEmpty)
                  Text(priceCaption!, style: RideUi.caption(context, size: 11)),
              ]),
            ]),
            ?footer,
            ]),
          ),
        ),
      ),
    );
  }
}
