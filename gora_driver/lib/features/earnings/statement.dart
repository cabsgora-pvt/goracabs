import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../history/ride_invoice.dart' show InvoiceCompany;
import '../history/ride_record.dart' show monthShort;

// The monthly earnings statement: Earnings → "Download statement" → a month
// of the last 12 → GET /rides/driver/earnings/statement?month=YYYY-MM (server:
// lib/earnings-statement, the same figures as the Earnings screen for that
// month) → a Gora Captain PDF, saved and shared like the ride invoice.
// The PDF is in English (its font, Roboto, has the ₹ sign but no Devanagari).

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
int _i(Object? v) => _d(v).round();
String _s(Object? v) => (v ?? '').toString();

/// One line of the statement's tables, by name.
class StatementRow {
  final Map<String, dynamic> raw;
  const StatementRow(this.raw);
  num n(String k) => _d(raw[k]);
  String s(String k) => _s(raw[k]);
}

/// The server's statement (see the route's header for the shape).
class EarningsStatement {
  final String month, from, to;
  final DateTime? generatedAt;
  final Map<String, dynamic> captain;
  final Map<String, dynamic> summary;
  final List<StatementRow> services, passes, walletLines, days;
  final Map<String, dynamic> wallet;
  const EarningsStatement({
    required this.month,
    required this.from,
    required this.to,
    this.generatedAt,
    this.captain = const {},
    this.summary = const {},
    this.services = const [],
    this.passes = const [],
    this.walletLines = const [],
    this.days = const [],
    this.wallet = const {},
  });

  static List<StatementRow> _rows(Object? v) =>
      v is List ? v.whereType<Map>().map((m) => StatementRow(Map<String, dynamic>.from(m))).toList() : const [];
  static Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};

  factory EarningsStatement.fromJson(Map<String, dynamic> j) {
    final wallet = _map(j['wallet']);
    return EarningsStatement(
      month: _s(j['month']),
      from: _s(j['from']),
      to: _s(j['to']),
      generatedAt: DateTime.tryParse(_s(j['generatedAt']))?.toLocal(),
      captain: _map(j['captain']),
      summary: _map(j['summary']),
      services: _rows(j['services']),
      passes: _rows(j['captainPasses']),
      walletLines: _rows(wallet['lines']),
      days: _rows(j['days']),
      wallet: wallet,
    );
  }

  num sum(String k) => _d(summary[k]);
  int get rides => _i(summary['rides']);
  num get rideEarnings => sum('rideEarnings');
  num get incentives => sum('incentives');
  num get totalEarnings => sum('totalEarnings');
  num get netEarnings => sum('netEarnings');

  /// Days with a ride or an incentive (the PDF lists only those).
  List<StatementRow> get activeDays => days.where((d) => d.n('rides') > 0 || d.n('incentive') != 0).toList();
}

const _monthsEn = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// 'YYYY-MM' → (year, month), or null.
(int, int)? _ym(String key) {
  final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(key);
  if (m == null) return null;
  final mo = int.parse(m.group(2)!);
  return mo < 1 || mo > 12 ? null : (int.parse(m.group(1)!), mo);
}

/// "November 2026" (English, for the PDF).
String statementMonthEnglish(String key) {
  final ym = _ym(key);
  return ym == null ? key : '${_monthsEn[ym.$2 - 1]} ${ym.$1}';
}

/// "Nov 2026" in the app's language (the month list).
String statementMonthLabel(String key) {
  final ym = _ym(key);
  return ym == null ? key : '${monthShort(ym.$2)} ${ym.$1}';
}

/// The last 12 months, newest first, by the IST calendar ('2026-12', …) —
/// the months the server makes statements for.
List<String> statementMonthsFor(DateTime now) {
  final ist = now.toUtc().add(const Duration(hours: 5, minutes: 30));
  return [
    for (var i = 0; i < 12; i++)
      () {
        final d = DateTime.utc(ist.year, ist.month - i, 1);
        return '${d.year}-${d.month.toString().padLeft(2, '0')}';
      }(),
  ];
}

/// "₹1,23,456" / "₹199.50": Indian grouping, paise only when there are any.
String statementRupees(num v) {
  final a = v.abs();
  var whole = a.truncate();
  var paise = ((a - whole) * 100).round();
  if (paise >= 100) {
    whole += 1;
    paise = 0;
  }
  var s = whole.toString();
  if (s.length > 3) {
    final last3 = s.substring(s.length - 3);
    var rest = s.substring(0, s.length - 3);
    final groups = <String>[];
    while (rest.length > 2) {
      groups.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) groups.insert(0, rest);
    s = '${groups.join(',')},$last3';
  }
  return '${v < 0 ? '-' : ''}₹$s${paise > 0 ? '.${paise.toString().padLeft(2, '0')}' : ''}';
}

/// The file the statement is saved under.
String statementFileName(String month) => 'Gora_earnings_statement_$month.pdf';

/// "1 Nov 2026" from 'YYYY-MM-DD' (English, for the PDF).
String _dayEn(String ymd) {
  final d = DateTime.tryParse(ymd);
  return d == null ? ymd : '${d.day} ${_monthsEn[d.month - 1].substring(0, 3)} ${d.year}';
}

/// 'YYYY-MM-DD' (IST) of an ISO time, or '' when it is not one.
String _istDate(String iso) {
  final t = DateTime.tryParse(iso);
  return t == null ? '' : t.toUtc().add(const Duration(hours: 5, minutes: 30)).toIso8601String().substring(0, 10);
}

/// English service names for the PDF.
String statementServiceName(String s) => switch (s) {
      'delivery' => 'Parcel',
      'rental' => 'Rental',
      'outstation' => 'Outstation',
      'hire_driver' => 'Hire a Driver',
      _ => 'Taxi',
    };

/// The summary's money lines, in order: (label, amount, kind). kind: '+' / '−'
/// an addition / a deduction, '=' a total, 'i' information (not added).
/// English — the PDF's own words.
List<(String, num, String)> statementSummaryLines(EarningsStatement s) => [
      ('Ride fares', s.sum('fares'), ''),
      if (s.sum('tips') != 0) ('Tips from riders', s.sum('tips'), '+'),
      if (s.sum('tolls') != 0) ('Tolls (passed through, no commission)', s.sum('tolls'), '+'),
      if (s.sum('parking') != 0) ('Parking (passed through, no commission)', s.sum('parking'), '+'),
      ('Total billed', s.sum('grossFares'), '='),
      ('Gora commission', s.sum('commission'), '−'),
      ('Ride earnings', s.rideEarnings, '='),
      ('  Cash rides', s.sum('cash'), 'i'),
      ('  Online / wallet rides', s.sum('online'), 'i'),
      ('Incentives', s.incentives, '+'),
      ('Total earnings', s.totalEarnings, '='),
      if (s.sum('captainPass') != 0) ('Captain Pass purchases', s.sum('captainPass'), '−'),
      ('Net earnings', s.netEarnings, '='),
      if (s.sum('outstationTolls') != 0) ('Outstation tolls repaid in hand (not earnings)', s.sum('outstationTolls'), 'i'),
    ];

/// The Gora Captain logo (the ride invoice's copy); null if it cannot be read.
Future<pw.MemoryImage?> _statementLogo() async {
  try {
    final b = await rootBundle.load('assets/images/invoice_logo.png');
    return pw.MemoryImage(b.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

pw.ThemeData? _theme;
Future<pw.ThemeData> _pdfTheme() async {
  final t = _theme;
  if (t != null) return t;
  final regular = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
  final bold = await rootBundle.load('assets/fonts/Roboto-Bold.ttf');
  return _theme = pw.ThemeData.withFont(base: pw.Font.ttf(regular), bold: pw.Font.ttf(bold));
}

/// The statement as PDF bytes (A4, Gora Captain branding as the ride invoice).
Future<Uint8List> buildStatementPdf(EarningsStatement s, {InvoiceCompany company = const InvoiceCompany()}) async {
  final theme = await _pdfTheme();
  final logo = await _statementLogo();
  const navy = PdfColor.fromInt(0xFF0A3CC8);
  const orange = PdfColor.fromInt(0xFFFF7A00);
  const grey = PdfColor.fromInt(0xFF6B7280);
  const line = PdfColor.fromInt(0xFFE5E7EB);
  const green = PdfColor.fromInt(0xFF16A34A);
  const headBg = PdfColor.fromInt(0xFFF3F4F6);
  final monthEn = statementMonthEnglish(s.month);
  final doc = pw.Document(title: 'Gora earnings statement $monthEn', author: company.displayName, theme: theme);
  // '− ₹x' for a deduction (or a negative addition), '+ ₹x' for an addition.
  String money(num v, String kind) {
    final minus = (kind == '−') != (v < 0);
    return '${minus ? '− ' : (kind == '+' ? '+ ' : '')}${statementRupees(v.abs())}';
  }

  String signed(num v) => v < 0 ? '− ${statementRupees(-v)}' : statementRupees(v);

  pw.Widget kv(String k, String v) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.SizedBox(width: 110, child: pw.Text(k, style: const pw.TextStyle(color: grey, fontSize: 10))),
          pw.Expanded(child: pw.Text(v, style: const pw.TextStyle(fontSize: 10))),
        ]),
      );

  pw.Widget title(String t) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
        child: pw.Text(t, style: pw.TextStyle(fontSize: 12.5, fontWeight: pw.FontWeight.bold, color: navy)),
      );

  pw.Widget moneyLine((String, num, String) l) {
    final (label, v, kind) = l;
    final total = kind == '=';
    final info = kind == 'i';
    final isNet = label == 'Net earnings' || label == 'Total earnings';
    final color = info ? grey : (isNet ? green : null);
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 4),
      decoration: total ? const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: line))) : null,
      child: pw.Row(children: [
        pw.Expanded(child: pw.Text(label, style: pw.TextStyle(fontSize: total ? 11.5 : 10.5, fontWeight: total ? pw.FontWeight.bold : null, color: color))),
        pw.Text(kind == '=' || kind == 'i' || kind == '' ? signed(v) : money(v, kind),
            style: pw.TextStyle(fontSize: total ? 11.5 : 10.5, fontWeight: total ? pw.FontWeight.bold : null, color: color)),
      ]),
    );
  }

  pw.Widget table(List<String> head, List<List<String>> rows, {List<String>? foot, Map<int, pw.TableColumnWidth>? widths}) {
    pw.Widget cell(String t, {bool bold = false, bool right = false, PdfColor? color}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          child: pw.Text(t, textAlign: right ? pw.TextAlign.right : pw.TextAlign.left,
              style: pw.TextStyle(fontSize: 9.5, fontWeight: bold ? pw.FontWeight.bold : null, color: color)),
        );
    return pw.Table(
      border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: line, width: 0.6), bottom: pw.BorderSide(color: line, width: 0.6)),
      columnWidths: widths,
      children: [
        pw.TableRow(decoration: const pw.BoxDecoration(color: headBg), children: [
          for (final (i, h) in head.indexed) cell(h, bold: true, right: i > 0, color: grey),
        ]),
        for (final r in rows) pw.TableRow(children: [for (final (i, c) in r.indexed) cell(c, right: i > 0)]),
        if (foot != null) pw.TableRow(children: [for (final (i, c) in foot.indexed) cell(c, bold: true, right: i > 0)]),
      ],
    );
  }

  final cap = s.captain;
  final days = s.activeDays;
  final w = s.wallet;
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 32),
    footer: (ctx) => pw.Column(children: [
      pw.Container(height: 1, color: line),
      pw.SizedBox(height: 5),
      pw.Row(children: [
        pw.Expanded(
          child: pw.Text('Computer-generated statement. Amounts in rupees; days are India time (IST).',
              style: const pw.TextStyle(fontSize: 8, color: grey)),
        ),
        pw.Text('Gora Captain · page ${ctx.pageNumber} of ${ctx.pagesCount}',
            style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: navy)),
      ]),
    ]),
    build: (_) => [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        if (logo != null) ...[
          pw.ClipRRect(horizontalRadius: 10, verticalRadius: 10, child: pw.Image(logo, width: 54, height: 54)),
          pw.SizedBox(width: 12),
        ],
        pw.Expanded(child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('GORA CAPTAIN', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: orange, letterSpacing: 1.2)),
          pw.Text(company.displayName, style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold, color: navy)),
          if (company.address.isNotEmpty) pw.Text(company.address, style: const pw.TextStyle(fontSize: 9, color: grey)),
          if (company.gstin.isNotEmpty) pw.Text('GSTIN: ${company.gstin}', style: const pw.TextStyle(fontSize: 9, color: grey)),
        ])),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text('EARNINGS STATEMENT', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          pw.Text(monthEn, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: navy)),
          pw.Text('${_dayEn(s.from)} – ${_dayEn(s.to)}', style: const pw.TextStyle(fontSize: 9, color: grey)),
        ]),
      ]),
      pw.SizedBox(height: 12),
      pw.Row(children: [
        pw.Expanded(flex: 3, child: pw.Container(height: 3, color: navy)),
        pw.Expanded(flex: 1, child: pw.Container(height: 3, color: orange)),
      ]),
      pw.SizedBox(height: 10),
      if (_s(cap['name']).isNotEmpty) kv('Captain', _s(cap['name'])),
      if (_s(cap['captainId']).isNotEmpty) kv('Captain ID', _s(cap['captainId'])),
      if (_s(cap['vehicleNumber']).isNotEmpty) kv('Vehicle no.', _s(cap['vehicleNumber']).toUpperCase()),
      if (_s(cap['vehicleType']).isNotEmpty) kv('Vehicle', _s(cap['vehicleType'])),
      if (_s(cap['zone']).isNotEmpty) kv('City', _s(cap['zone'])),
      kv('Rides completed', '${s.rides}${s.sum('distanceKm') > 0 ? ' · ${s.sum('distanceKm')} km' : ''}'),
      if (s.generatedAt != null)
        kv('Generated', '${s.generatedAt!.day} ${_monthsEn[s.generatedAt!.month - 1].substring(0, 3)} ${s.generatedAt!.year}, '
            '${s.generatedAt!.hour.toString().padLeft(2, '0')}:${s.generatedAt!.minute.toString().padLeft(2, '0')}'),
      title('Summary'),
      for (final l in statementSummaryLines(s)) moneyLine(l),
      if (s.services.isNotEmpty) ...[
        title('Rides by service'),
        table(
          ['Service', 'Rides', 'Billed', 'Commission', 'Tips', 'Earnings'],
          [
            for (final r in s.services)
              [statementServiceName(r.s('service')), '${r.n('rides').round()}', statementRupees(r.n('grossFares')), statementRupees(r.n('commission')), statementRupees(r.n('tips')), statementRupees(r.n('earnings'))],
          ],
          widths: {0: const pw.FlexColumnWidth(2.2)},
        ),
      ],
      if (s.passes.isNotEmpty) ...[
        title('Captain Pass purchases'),
        table(
          ['Date', 'Plan', 'Price', 'GST', 'Paid'],
          [
            for (final p in s.passes)
              [_dayEn(_istDate(p.s('at'))), p.s('planName'), statementRupees(p.n('price')), statementRupees(p.n('gst')), '${statementRupees(p.n('total'))} (${p.s('paidVia') == 'razorpay' ? 'online' : 'wallet'})'],
          ],
          foot: ['Total', '', '', '', statementRupees(s.sum('captainPass'))],
          widths: {1: const pw.FlexColumnWidth(2.2)},
        ),
      ],
      title('Wallet'),
      if (s.walletLines.isEmpty)
        pw.Text('No wallet entries this month.', style: const pw.TextStyle(fontSize: 10, color: grey))
      else
        table(
          ['Entry', 'Credit', 'Debit'],
          [
            for (final l in s.walletLines)
              [l.s('label'), l.n('credit') != 0 ? statementRupees(l.n('credit')) : '—', l.n('debit') != 0 ? statementRupees(l.n('debit')) : '—'],
          ],
          foot: ['Total', statementRupees(_d(w['credits'])), statementRupees(_d(w['debits']))],
          widths: {0: const pw.FlexColumnWidth(3.2)},
        ),
      if (_d(w['withdrawals']) != 0)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 6),
          child: pw.Text('Withdrawals this month (requested, less any returned): ${signed(_d(w['withdrawals']))}',
              style: const pw.TextStyle(fontSize: 10)),
        ),
      title('Day by day'),
      if (days.isEmpty)
        pw.Text('No rides this month.', style: const pw.TextStyle(fontSize: 10, color: grey))
      else
        table(
          ['Date', 'Rides', 'Earnings', 'Commission', 'Tips', 'Incentive'],
          [
            for (final d in days)
              [_dayEn(d.s('date')), '${d.n('rides').round()}', statementRupees(d.n('earnings')), statementRupees(d.n('commission')), statementRupees(d.n('tips')), statementRupees(d.n('incentive'))],
          ],
          foot: ['Total', '${s.rides}', statementRupees(s.rideEarnings), statementRupees(s.sum('commission')), statementRupees(s.sum('tips')), statementRupees(s.incentives)],
          widths: {0: const pw.FlexColumnWidth(1.6)},
        ),
    ],
  ));
  return doc.save();
}

/// Reads the month's statement from the server. Throws a translated message.
Future<EarningsStatement> fetchStatement(String month) async {
  final res = await DriverApiService.get('/rides/driver/earnings/statement?month=$month');
  if (res['error'] != null) {
    throw StatementError('${res['code']}' == 'BAD_MONTH'
        ? 'Statements are available for the last 12 months.'.tr
        : 'Could not make your statement. Please try again.'.tr);
  }
  return EarningsStatement.fromJson(res);
}

class StatementError implements Exception {
  final String message;
  const StatementError(this.message);
  @override
  String toString() => message;
}

/// Makes the month's statement, saves it in the app's documents folder and
/// opens the share sheet. Returns the saved file's path, or null with a
/// message shown.
Future<String?> downloadStatement(BuildContext context, String month) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final s = await fetchStatement(month);
    final company = await InvoiceCompany.load();
    final bytes = await buildStatementPdf(s, company: company);
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}${statementFileName(month)}');
    await file.writeAsBytes(bytes, flush: true);
    final what = 'Gora earnings statement ${statementMonthEnglish(month)}';
    try {
      await Share.shareXFiles([XFile(file.path, mimeType: 'application/pdf')], subject: what, text: what);
    } catch (_) {
      messenger?.showSnackBar(SnackBar(content: Text('Statement saved: {name}'.trf({'name': statementFileName(month)}))));
    }
    return file.path;
  } on StatementError catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message), backgroundColor: Cap.red));
  } catch (_) {
    messenger?.showSnackBar(SnackBar(content: Text('Could not make your statement. Please try again.'.tr), backgroundColor: Cap.red));
  }
  return null;
}

/// "Download statement": pick a month of the last 12, then the PDF is made
/// and shared (a spinner meanwhile).
Future<void> showStatementSheet(BuildContext context, {DateTime? now}) async {
  final months = statementMonthsFor(now ?? DateTime.now());
  final month = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Cap.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(padding: EdgeInsets.only(top: 12), child: CapSheetHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('Download statement'.tr, style: Cap.title(size: 18)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('A PDF of one month: rides, commission, tips, incentives, Captain Pass and wallet.'.tr,
                style: Cap.caption(size: 12.5)),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final (i, m) in months.indexed)
                ListTile(
                  key: ValueKey('statement_month_$m'),
                  leading: Icon(Icons.calendar_month_rounded, color: Cap.accent),
                  title: Text(statementMonthLabel(m), style: Cap.body(size: 15, weight: FontWeight.w700)),
                  subtitle: i == 0 ? Text('This month so far'.tr, style: Cap.caption(size: 12)) : null,
                  trailing: Icon(Icons.picture_as_pdf_rounded, color: Cap.muted),
                  onTap: () => Navigator.pop(c, m),
                ),
            ]),
          ),
        ]),
      ),
    ),
  );
  if (month == null || !context.mounted) return;
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        key: const ValueKey('statement_busy'),
        backgroundColor: Cap.surface,
        content: Row(children: [
          SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Cap.accent)),
          const SizedBox(width: 16),
          Expanded(child: Text('Making your statement…'.tr, style: Cap.body(size: 14))),
        ]),
      ),
    ),
  );
  try {
    await downloadStatement(context, month);
  } finally {
    if (nav.mounted) nav.pop();
  }
}
