import '../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Parcel package sizes, from the admin (Settings → User app → Parcel sizes):
// GET /api/app-config?app=user → config.parcel.sizes =
//   [{ key: 'small', label: 'Small', maxKg: 5, note: 'Documents, keys, phone' }, …]
//
// Each size is a weight limit. The parcel is quoted (/fare/estimate weightKg)
// and booked (/rides/book packageSize + weightKg) at the size's maxKg — the
// quote is signed over the weight, so both send exactly the same number.
//
// The server always sends the list (1–6 sizes, maxKg 1–50, label ≤ 20,
// note ≤ 60). An older server sends none: then [kDefaultParcelSizes].
// ─────────────────────────────────────────────────────────────────────────────

/// One size the rider can pick.
class ParcelSize {
  /// Sent as `packageSize`.
  final String key;

  /// The admin's name for it ("Small"), shown through [shownLabel].
  final String label;

  /// The weight limit, sent as `weightKg` with the quote and the booking.
  final num maxKg;

  /// What fits ("Documents, keys, phone"); may be empty.
  final String note;

  const ParcelSize({required this.key, required this.label, required this.maxKg, this.note = ''});

  /// The label in the app's language: the built-in English names have Hindi;
  /// a name the admin typed is shown as typed.
  String get shownLabel => _builtInLabels.contains(label) ? label.tr : label;

  /// The note in the app's language, on the same rule as [shownLabel].
  String get shownNote => _builtInNotes.contains(note) ? note.tr : note;

  /// "Up to 5 kg".
  String get limitText => 'Up to {n} kg'.trf({'n': kgText(maxKg)});

  @override
  bool operator ==(Object other) =>
      other is ParcelSize && other.key == key && other.label == label && other.maxKg == maxKg && other.note == note;

  @override
  int get hashCode => Object.hash(key, label, maxKg, note);

  @override
  String toString() => 'ParcelSize($key, $label, $maxKg kg)';
}

/// What an older server (no `config.parcel`) means: the admin's defaults.
const kDefaultParcelSizes = <ParcelSize>[
  ParcelSize(key: 'small', label: 'Small', maxKg: 5, note: 'Documents, keys, phone'),
  ParcelSize(key: 'medium', label: 'Medium', maxKg: 10, note: 'Shoebox, laptop, bag'),
];

/// The most sizes the admin may save (and the app shows).
const kMaxParcelSizes = 6;

/// The heaviest parcel the server quotes or books (its MAX_PARCEL_WEIGHT_KG);
/// above it a quote or booking is refused (400 WEIGHT_TOO_HIGH). A size over
/// it is never offered.
const int kMaxParcelKg = 500;

// The English the server's defaults use. Translated with `.tr` — the Hindi is
// in hiRide; anything else the admin wrote is shown as written.
const _builtInLabels = {'Small', 'Medium', 'Large'};
const _builtInNotes = {'Documents, keys, phone', 'Shoebox, laptop, bag'};

/// "5", "2.5": a kg figure without a needless ".0".
String kgText(num kg) => kg == kg.roundToDouble() ? kg.round().toString() : kg.toString();

/// The sizes in the app config [cfg] (`config.parcel.sizes`), in the admin's
/// order. An entry needs a key and a positive maxKg of at most [kMaxParcelKg]
/// (one the server would refuse to price is left out); the label falls back to
/// the key. A repeated key counts once, and at most [kMaxParcelSizes] are
/// kept. No usable entry (an older server, a broken list) gives
/// [kDefaultParcelSizes].
List<ParcelSize> parcelSizesFrom(Map? cfg) {
  final parcel = cfg?['parcel'];
  final list = parcel is Map ? parcel['sizes'] : null;
  if (list is! List) return kDefaultParcelSizes;
  final out = <ParcelSize>[];
  final seen = <String>{};
  for (final e in list.whereType<Map>()) {
    final key = (e['key'] ?? '').toString().trim();
    final kg = e['maxKg'] is num ? e['maxKg'] as num : num.tryParse('${e['maxKg'] ?? ''}');
    if (key.isEmpty || kg == null || !kg.isFinite || kg <= 0 || kg > kMaxParcelKg || !seen.add(key)) continue;
    final label = (e['label'] ?? '').toString().trim();
    out.add(ParcelSize(
      key: key,
      label: label.isEmpty ? key : label,
      maxKg: kg,
      note: (e['note'] ?? '').toString().trim(),
    ));
    if (out.length == kMaxParcelSizes) break;
  }
  return out.isEmpty ? kDefaultParcelSizes : out;
}
