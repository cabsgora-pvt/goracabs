import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../utils/vehicle_art.dart';
import 'ride_tokens.dart';
import 'vehicle_option_row.dart';

/// The black of the main button on Ola-style service sheets (light mode;
/// dark keeps the brand orange).
const kBlackCta = Color(0xFF111111);

/// One of the three features under a service's heading (Ola's sheets have a
/// row like it). The label is already translated; "\n" splits it in two lines.
class PerkItem {
  final IconData icon;
  final String label;
  const PerkItem(this.icon, this.label);
}

/// Three features side by side: an icon in a round tile, a short label.
class PerkRow extends StatelessWidget {
  final List<PerkItem> perks;
  const PerkRow({super.key, required this.perks});

  @override
  Widget build(BuildContext context) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final p in perks) Expanded(child: _perk(context, p))],
      );

  static Widget _perk(BuildContext context, PerkItem p) => Column(children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
          child: Icon(p.icon, size: 22, color: RideUi.ink(context)),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Text(p.label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: RideUi.caption(context, size: 12).copyWith(height: 1.25)),
        ),
      ]);
}

/// "Our fleet" as Ola's sheets have it: the heading, a picture of three of
/// the kind, and the models under it ("Swift Dzire, Etios or similar"), plus a
/// line under them if given.
///
/// The picture is the bundled fleet art for the vehicle type's name ([kind],
/// else [name]; see vehicleFleetAsset); a kind we have none for shows the
/// vehicle's own picture instead ([networkUrl] / [asset] / [fallbackIcon]).
class FleetCard extends StatelessWidget {
  /// The key of the section's picture and text (tests find it by it).
  final Key? tileKey;

  /// The vehicle's name as shown (read out for the picture).
  final String name;

  /// The admin's name for the type ("Prime Sedan") when [name] is translated.
  final String? kind;
  final String? networkUrl;
  final String? asset;
  final IconData fallbackIcon;
  final List<dynamic>? models;
  final String subtitle;
  const FleetCard({
    super.key,
    this.tileKey,
    required this.name,
    this.kind,
    this.networkUrl,
    this.asset,
    this.fallbackIcon = Icons.directions_car,
    this.models,
    this.subtitle = '',
  });

  /// The admin's models, blanks left out.
  static List<String> modelsOf(dynamic v) =>
      v is List ? v.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList() : const <String>[];

  /// The fleet picture's size: the art is 3.4 : 1, the vehicles drawn from
  /// its left edge, so they sit under the heading like Ola's.
  static const pictureHeight = 68.0;
  static const pictureWidth = pictureHeight * 3.4;

  @override
  Widget build(BuildContext context) {
    final list = modelsOf(models);
    final sub = subtitle.trim();
    final fleet = vehicleFleetAsset(kind ?? name);
    Widget own() => Align(
          alignment: Alignment.centerLeft,
          child: VehicleThumb(networkUrl: networkUrl, asset: asset, fallbackIcon: fallbackIcon, size: 72),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text('Our fleet'.tr, style: RideUi.title(context, size: 17)),
      const SizedBox(height: 8),
      Column(
        key: tileKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            label: name,
            image: true,
            child: fleet == null
                ? own()
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Image.asset(
                      fleet,
                      key: const ValueKey('fleet-picture'),
                      width: pictureWidth,
                      height: pictureHeight,
                      fit: BoxFit.contain,
                      alignment: Alignment.centerLeft,
                      errorBuilder: (_, _, _) => own(),
                    ),
                  ),
          ),
          if (list.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('{models} or similar'.trf({'models': list.join(', ')}), maxLines: 3, overflow: TextOverflow.ellipsis,
                style: RideUi.caption(context, size: 14).copyWith(height: 1.35)),
          ],
          if (sub.isNotEmpty) ...[
            SizedBox(height: list.isEmpty ? 8 : 2),
            Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 13)),
          ],
        ],
      ),
    ]);
  }
}

/// The picture tile at the top of a service sheet (Ola's sheets have one):
/// the vehicle standing in front of a few buildings, on a rounded square.
/// The vehicle is the same picture as its row's (see [VehiclePicture]).
class VehicleHeroTile extends StatelessWidget {
  final String? networkUrl;
  final String? asset;
  final IconData fallbackIcon;
  final double size;
  const VehicleHeroTile({
    super.key,
    this.networkUrl,
    this.asset,
    this.fallbackIcon = Icons.directions_car,
    this.size = 84,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(fit: StackFit.expand, children: [
          Image.asset(vehicleBackdropAsset(dark: dark), fit: BoxFit.cover,
              errorBuilder: (_, _, _) => ColoredBox(color: RideUi.tile(context))),
          Positioned(
            left: size * 0.05,
            right: size * 0.05,
            bottom: size * 0.07,
            height: size * 0.62,
            child: VehiclePicture(
              networkUrl: networkUrl,
              asset: asset,
              fallbackIcon: fallbackIcon,
              width: size * 0.9,
              height: size * 0.62,
              alignment: Alignment.bottomCenter,
            ),
          ),
        ]),
      ),
    );
  }
}
