import '../../../l10n/l10n.dart';

/// A parcel's size as the driver reads it. The rider app now books a size by
/// its key ("small", "medium" — Admin → Parcel sizes) where it used to send
/// "S" / "M" / "L"; both read as a word. Any other key is shown as a name:
/// "extra_large" → "Extra large". A stored label ("Medium") stays as it is.
String parcelSizeLabel(String key) {
  final k = key.trim();
  switch (k.toLowerCase()) {
    case 'small':
    case 's':
      return 'Small'.tr;
    case 'medium':
    case 'm':
      return 'Medium'.tr;
    case 'large':
    case 'l':
      return 'Large'.tr;
  }
  if (k.isEmpty) return '';
  final words = k.replaceAll('_', ' ');
  return words[0].toUpperCase() + words.substring(1);
}
