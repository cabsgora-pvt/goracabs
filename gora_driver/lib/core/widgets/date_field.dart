import 'package:flutter/material.dart';
import '../constants/app_colors.dart';
import '../theme/app_theme.dart';
import '../../l10n/l10n.dart';

// ── Shared date helpers + a premium date-input field ──
// Use these everywhere a date is shown or entered so the whole app is
// consistent: dd-MM-yyyy format and one branded picker.

/// Format a date as dd-MM-yyyy (e.g. 05-07-2026).
String fmtDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-${d.month.toString().padLeft(2, '0')}-${d.year}';

/// Parse a stored date string. Accepts dd-MM-yyyy (our format) and
/// yyyy-MM-dd / ISO (legacy) so old data still opens correctly.
DateTime? parseDate(String? s) {
  if (s == null || s.trim().isEmpty) return null;
  final t = s.trim();
  // dd-MM-yyyy
  final m = RegExp(r'^(\d{2})-(\d{2})-(\d{4})$').firstMatch(t);
  if (m != null) {
    return DateTime(int.parse(m.group(3)!), int.parse(m.group(2)!), int.parse(m.group(1)!));
  }
  return DateTime.tryParse(t); // yyyy-MM-dd or full ISO
}

/// Takes the keyboard down for good before a picker or another page opens.
///
/// `FocusScope.of(context).unfocus()` is not enough: it unfocuses the page's
/// focus scope, but the scope still remembers its text field, and when the
/// picker (or the pushed page) closes, the page's route hands focus back to
/// that field — the keyboard came up again over the form (Add vehicle, live
/// test 2026-12-23). Unfocusing the focused field itself clears that memory.
void dismissKeyboard() => FocusManager.instance.primaryFocus?.unfocus();

/// Show a brand-themed date picker. The keyboard goes down first and stays
/// down when the picker closes ([dismissKeyboard]).
Future<DateTime?> pickDate(BuildContext context, {DateTime? initial, DateTime? first, DateTime? last}) {
  dismissKeyboard();
  final now = DateTime.now();
  return showDatePicker(
    context: context,
    initialDate: initial ?? now,
    firstDate: first ?? DateTime(now.year - 10),
    lastDate: last ?? DateTime(now.year + 20),
    builder: (context, child) {
      // Brand colours on the theme's own surface: light or dark.
      final dark = Theme.of(context).brightness == Brightness.dark;
      final accent = dark ? AppColors.primaryLight : AppColors.primary;
      return Theme(
      data: Theme.of(context).copyWith(
        colorScheme: dark
            ? const ColorScheme.dark(
                primary: AppColors.primaryLight,
                onPrimary: Colors.white,
                surface: AppTheme.darkSurface,
                onSurface: Color(0xFFECEFF6),
              )
            : const ColorScheme.light(
                primary: AppColors.primary,
                onPrimary: Colors.white,
                onSurface: Color(0xFF0D1B2A),
              ),
        textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: accent)),
        datePickerTheme: DatePickerThemeData(
          backgroundColor: dark ? AppTheme.darkSurface : Colors.white,
          surfaceTintColor: Colors.transparent,
        ),
      ),
      child: child!,
    );
    },
  );
}

/// A premium, tappable date field: label + calendar chip + value in dd-MM-yyyy.
class DateField extends StatelessWidget {
  final String label;
  final DateTime? value;
  final String hint;
  final VoidCallback onTap;
  const DateField({super.key, required this.label, required this.value, required this.onTap, this.hint = 'Select date'});

  @override
  Widget build(BuildContext context) {
    final has = value != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.textDark, fontSize: 13.5)),
      const SizedBox(height: 8),
      Material(
        color: AppColors.cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: AppColors.divider),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
            child: Row(children: [
              Icon(Icons.calendar_month_rounded, size: 20, color: AppColors.textDark),
              const SizedBox(width: 12),
              Expanded(
                child: Text(has ? fmtDate(value!) : hint.tr,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: has ? AppColors.textDark : AppColors.textGrey,
                        fontWeight: has ? FontWeight.w700 : FontWeight.w500, fontSize: 14.5)),
              ),
              Icon(Icons.expand_more_rounded, color: AppColors.textGrey, size: 20),
            ]),
          ),
        ),
      ),
    ]);
  }
}
