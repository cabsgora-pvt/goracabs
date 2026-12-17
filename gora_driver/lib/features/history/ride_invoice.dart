import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import '../../core/constants/app_colors.dart';
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'ride_fare_lines.dart';
import 'ride_record.dart';

/// Gora's details for the invoice header — GET /app-config?app=driver →
/// `company` {name (or legalName), gstin, address, sac, gstPercent} (admin
/// Settings → General). No GSTIN set → none is printed, never a made-up one.
class InvoiceCompany {
  final String name, gstin, address, sac;
  final num gstPercent;
  /// C2: whether Gora can issue a tax invoice (a GSTIN is set). Null from
  /// servers before C2.
  final bool? taxInvoice;
  const InvoiceCompany({this.name = '', this.gstin = '', this.address = '', this.sac = '', this.gstPercent = 0, this.taxInvoice});

  static const fallbackName = 'Gora Cabs';
  String get displayName => name.isNotEmpty ? name : fallbackName;

  factory InvoiceCompany.fromJson(Object? j) {
    if (j is! Map) return const InvoiceCompany();
    String s(String k) => (j[k] ?? '').toString().trim();
    final g = j['gstPercent'];
    return InvoiceCompany(
      name: s('name').isNotEmpty ? s('name') : s('legalName'),
      gstin: s('gstin').toUpperCase(), address: s('address'), sac: s('sac'),
      gstPercent: g is num ? g : num.tryParse('${g ?? ''}') ?? 0,
      taxInvoice: j['taxInvoice'] is bool ? j['taxInvoice'] as bool : null,
    );
  }

  static InvoiceCompany? _cached;

  /// The company details, read once per app run. Never throws: without them
  /// the invoice still has the ride and "Gora Cabs" on top.
  static Future<InvoiceCompany> load() async {
    final c = _cached;
    if (c != null) return c;
    try {
      final res = await DriverApiService.getAppConfig();
      final j = res['company'] ?? (res['config'] is Map ? (res['config'] as Map)['company'] : null);
      if (res['error'] == null && j is Map) return _cached = InvoiceCompany.fromJson(j);
    } catch (_) {}
    return const InvoiceCompany();
  }

  @visibleForTesting
  static void resetCache() => _cached = null;
}

/// Who the invoice is for (the driver's own copy). Deliberately no phone
/// number: an invoice shows neither the driver's nor the rider's.
class InvoiceDriver {
  final String name, vehicleNumber;
  const InvoiceDriver({this.name = '', this.vehicleNumber = ''});
}

/// What the document is (C2): a TAX INVOICE only when the server says so
/// (`taxInvoice: true`); a RECEIPT, without any GST line, when it says false.
/// Servers before C2 say nothing: a receipt when no GST applies (gstPercent
/// 0), otherwise today's "Ride invoice" with its GST note ([legacy]).
enum InvoiceKind { taxInvoice, receipt, legacy }

/// The ride's own `taxInvoice` (ride detail), else the company's
/// (app-config), else the old rule.
InvoiceKind invoiceKindFor(RideRecord r, InvoiceCompany c) {
  final own = r.raw['taxInvoice'];
  final known = own is bool ? own : c.taxInvoice;
  if (known == true) return InvoiceKind.taxInvoice;
  if (known == false) return InvoiceKind.receipt;
  return c.gstPercent > 0 ? InvoiceKind.legacy : InvoiceKind.receipt;
}

/// The PDF's heading (English: the PDF font has no Devanagari).
String invoiceHeading(InvoiceKind k) => switch (k) {
      InvoiceKind.taxInvoice => 'TAX INVOICE',
      InvoiceKind.receipt => 'RECEIPT',
      InvoiceKind.legacy => 'Ride invoice',
    };

/// "GC-1A2B3C4D": the ride's id, short and upper-case.
String invoiceNumberOf(RideRecord r) {
  final id = r.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
  final tail = id.length > 8 ? id.substring(id.length - 8) : id;
  return 'GC-${tail.toUpperCase()}';
}

/// The file name the invoice is saved under.
String invoiceFileNameOf(RideRecord r) => 'Gora_ride_invoice_${invoiceNumberOf(r)}.pdf';

/// Whether a ride can have an invoice: a completed ride with a fare.
bool invoiceAvailableFor(RideRecord r) => r.isCompleted && r.totalFare > 0;

pw.ThemeData? _theme;

/// The Gora Captain logo for the invoice header (a 256 px copy of the app
/// logo); null if it cannot be read — the invoice is printed without it.
@visibleForTesting
Future<pw.MemoryImage?> invoiceLogo() async {
  try {
    final b = await rootBundle.load('assets/images/invoice_logo.png');
    return pw.MemoryImage(b.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

Future<pw.ThemeData> _pdfTheme() async {
  final t = _theme;
  if (t != null) return t;
  // Roboto has the ₹ sign; the PDF built-in fonts do not.
  final regular = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
  final bold = await rootBundle.load('assets/fonts/Roboto-Bold.ttf');
  return _theme = pw.ThemeData.withFont(base: pw.Font.ttf(regular), bold: pw.Font.ttf(bold));
}

/// The rows of the invoice's ride section (label, value), in order.
/// In English: the PDF's font (Roboto, for the ₹ sign) has no Devanagari, and
/// a tax invoice is read by others too. Names only — no phone numbers.
List<(String, String)> invoiceRideRows(RideRecord r, InvoiceDriver d, {InvoiceKind kind = InvoiceKind.legacy}) => [
      (kind == InvoiceKind.receipt ? 'Receipt no.' : 'Invoice no.', invoiceNumberOf(r)),
      ('Date', fmtDateTime(r.when, english: true)),
      ('Service', r.serviceLabelIn(english: true)),
      if (r.vehicleType.isNotEmpty) ('Vehicle', r.vehicleType),
      if (d.name.isNotEmpty) ('Captain', d.name),
      if (d.vehicleNumber.isNotEmpty) ('Vehicle no.', d.vehicleNumber.toUpperCase()),
      ('Rider', r.riderNameIn(english: true)),
      ('Pickup', r.pickup.isNotEmpty ? r.pickup : '—'),
      for (final (i, s) in r.stops.indexed) ('Stop ${i + 1}', s),
      ('Drop', r.drop.isNotEmpty ? r.drop : '—'),
      if (r.startedAt != null) ('Started', fmtDateTime(r.startedAt, english: true)),
      if (r.completedAt != null) ('Ended', fmtDateTime(r.completedAt, english: true)),
      if (r.distanceKm > 0) ('Distance', '${r.distanceKm == r.distanceKm.roundToDouble() ? r.distanceKm.toStringAsFixed(0) : r.distanceKm.toStringAsFixed(1)} km'),
      if (r.durationMin > 0) ('Ride time', '${r.durationMin} min'),
      ('Payment', '${r.paymentLabelIn(english: true)}${r.paymentStatus == 'paid' ? ' · Paid' : ''}'),
    ];

/// The ride's invoice as PDF bytes (A4, the driver's copy): Gora's details,
/// the ride, the fare line by line, the commission and the driver's earning.
Future<Uint8List> buildRideInvoicePdf(RideRecord r, {InvoiceCompany company = const InvoiceCompany(), InvoiceDriver driver = const InvoiceDriver()}) async {
  final theme = await _pdfTheme();
  final logo = await invoiceLogo();
  final kind = invoiceKindFor(r, company);
  final receipt = kind == InvoiceKind.receipt;
  final doc = pw.Document(
      title: '${receipt ? 'Gora ride receipt' : 'Gora ride invoice'} ${invoiceNumberOf(r)}', author: company.displayName, theme: theme);
  const navy = PdfColor.fromInt(0xFF0A3CC8);
  // Gora Captain branding (Dec 2026): the logo, its blue + orange.
  const orange = PdfColor.fromInt(0xFFFF7A00);
  const grey = PdfColor.fromInt(0xFF6B7280);
  const line = PdfColor.fromInt(0xFFE5E7EB);
  final lines = fareLinesOf(r, english: true);

  pw.Widget kv(String k, String v, {bool bold = false, PdfColor? color, double size = 10.5}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 3),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.SizedBox(width: 120, child: pw.Text(k, style: pw.TextStyle(color: grey, fontSize: size))),
          pw.Expanded(child: pw.Text(v, style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : null, color: color))),
        ]),
      );

  pw.Widget money(FareLine l) {
    final sign = l.kind == FareLineKind.deduction ? '− ' : '';
    final strong = l.kind == FareLineKind.total || l.kind == FareLineKind.earning;
    final color = l.kind == FareLineKind.earning ? const PdfColor.fromInt(0xFF16A34A) : (l.kind == FareLineKind.info ? grey : null);
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 5),
      decoration: l.kind == FareLineKind.total
          ? const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: line), bottom: pw.BorderSide(color: line)))
          : null,
      child: pw.Row(children: [
        pw.Expanded(child: pw.Text(l.label, style: pw.TextStyle(fontSize: strong ? 11.5 : 10.5, fontWeight: strong ? pw.FontWeight.bold : null, color: color))),
        pw.Text('$sign${rupees(l.amount)}', style: pw.TextStyle(fontSize: strong ? 11.5 : 10.5, fontWeight: strong ? pw.FontWeight.bold : null, color: color)),
      ]),
    );
  }

  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 32),
    build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
      // Header: the Gora Captain logo, Gora's details · "TAX INVOICE" /
      // "RECEIPT" (C2). The legal name, GSTIN and amounts are unchanged.
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        if (logo != null) ...[
          pw.ClipRRect(horizontalRadius: 10, verticalRadius: 10, child: pw.Image(logo, width: 58, height: 58)),
          pw.SizedBox(width: 12),
        ],
        pw.Expanded(child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('GORA CAPTAIN', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: orange, letterSpacing: 1.2)),
          pw.Text(company.displayName, style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold, color: navy)),
          if (company.address.isNotEmpty) pw.Text(company.address, style: const pw.TextStyle(fontSize: 9.5, color: grey)),
          if (company.gstin.isNotEmpty) pw.Text('GSTIN: ${company.gstin}', style: const pw.TextStyle(fontSize: 9.5, color: grey)),
        ])),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text(invoiceHeading(kind), style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
          pw.Text('Captain copy', style: const pw.TextStyle(fontSize: 9.5, color: grey)),
        ]),
      ]),
      pw.SizedBox(height: 14),
      // The brand bar: blue, then orange (as the logo's two loops).
      pw.Row(children: [
        pw.Expanded(flex: 3, child: pw.Container(height: 3, color: navy)),
        pw.Expanded(flex: 1, child: pw.Container(height: 3, color: orange)),
      ]),
      pw.SizedBox(height: 14),
      for (final (k, v) in invoiceRideRows(r, driver, kind: kind)) kv(k, v),
      pw.SizedBox(height: 16),
      pw.Text('Fare details', style: pw.TextStyle(fontSize: 12.5, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 6),
      for (final l in lines) money(l),
      pw.SizedBox(height: 14),
      // A receipt has no GST line (C2).
      if (!receipt && company.gstPercent > 0)
        pw.Text(
            'Fares include GST at ${company.gstPercent == company.gstPercent.roundToDouble() ? company.gstPercent.toStringAsFixed(0) : company.gstPercent} % '
            '(SAC ${company.sac.isNotEmpty ? company.sac : '996412'}).',
            style: const pw.TextStyle(fontSize: 9, color: grey)),
      pw.Spacer(),
      pw.Container(height: 1, color: line),
      pw.SizedBox(height: 6),
      pw.Row(children: [
        pw.Expanded(
          child: pw.Text(receipt ? 'This is a computer-generated receipt and needs no signature.' : 'This is a computer-generated invoice and needs no signature.',
              style: const pw.TextStyle(fontSize: 8.5, color: grey)),
        ),
        pw.Text('Gora Captain', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: navy)),
      ]),
    ]),
  ));
  return doc.save();
}

/// Builds the invoice, saves it in the app's documents folder and opens the
/// share sheet. Returns the saved file's path, or null with a message shown.
Future<String?> downloadRideInvoice(BuildContext context, RideRecord r, {InvoiceDriver driver = const InvoiceDriver()}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (!invoiceAvailableFor(r)) {
    messenger?.showSnackBar(SnackBar(content: Text('An invoice is available for completed rides only'.tr)));
    return null;
  }
  try {
    final company = await InvoiceCompany.load();
    final bytes = await buildRideInvoicePdf(r, company: company, driver: driver);
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}${invoiceFileNameOf(r)}');
    await file.writeAsBytes(bytes, flush: true);
    try {
      await Share.shareXFiles([XFile(file.path, mimeType: 'application/pdf')],
          subject: 'Gora ride invoice ${invoiceNumberOf(r)}', text: 'Gora ride invoice ${invoiceNumberOf(r)}');
    } catch (_) {
      // Saved even when no share sheet could open.
      messenger?.showSnackBar(SnackBar(content: Text('Invoice saved: {name}'.trf({'name': invoiceFileNameOf(r)}))));
    }
    return file.path;
  } catch (e) {
    messenger?.showSnackBar(SnackBar(
        content: Text('Could not make the invoice. Please try again.'.tr), backgroundColor: AppColors.red));
    return null;
  }
}

/// Under a completed ride's details: who issues its invoice — Gora's legal
/// name, address and GSTIN, as the PDF prints them. Nothing until /app-config
/// answers with a company; no GSTIN line when the admin has not set one.
/// Never a phone number.
class InvoiceCompanyNote extends StatefulWidget {
  const InvoiceCompanyNote({super.key});
  @override
  State<InvoiceCompanyNote> createState() => _InvoiceCompanyNoteState();
}

class _InvoiceCompanyNoteState extends State<InvoiceCompanyNote> {
  InvoiceCompany? _c;

  @override
  void initState() {
    super.initState();
    InvoiceCompany.load().then((c) {
      if (mounted) setState(() => _c = c);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null || (c.name.isEmpty && c.gstin.isEmpty && c.address.isEmpty)) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('invoice_company'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(children: [
        Text((c.taxInvoice == false || (c.taxInvoice == null && c.gstPercent <= 0)) ? 'Receipt issued by'.tr : 'Invoice issued by'.tr,
            key: const ValueKey('invoice_issued_by'), textAlign: TextAlign.center, style: Cap.caption(size: 11.5)),
        const SizedBox(height: 2),
        Text(c.displayName, textAlign: TextAlign.center, style: Cap.body(size: 12.5, weight: FontWeight.w700)),
        if (c.address.isNotEmpty)
          Text(c.address, textAlign: TextAlign.center, style: Cap.caption(size: 11.5)),
        if (c.gstin.isNotEmpty)
          Text('GSTIN: {gstin}'.trf({'gstin': c.gstin}),
              key: const ValueKey('invoice_gstin'),
              textAlign: TextAlign.center,
              style: Cap.body(size: 12, weight: FontWeight.w700)),
      ]),
    );
  }
}

/// A "Download invoice" button: shows a spinner while the PDF is made.
class InvoiceButton extends StatefulWidget {
  final RideRecord ride;
  final InvoiceDriver driver;
  /// Icon only (list rows) instead of the full-width button.
  final bool compact;
  const InvoiceButton({super.key, required this.ride, this.driver = const InvoiceDriver(), this.compact = false});
  @override
  State<InvoiceButton> createState() => _InvoiceButtonState();
}

class _InvoiceButtonState extends State<InvoiceButton> {
  bool _busy = false;

  Future<void> _go() async {
    if (_busy) return;
    setState(() => _busy = true);
    await downloadRideInvoice(context, widget.ride, driver: widget.driver);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    // The ride says it is a receipt (C2): say so on the button too.
    final label = widget.ride.raw['taxInvoice'] == false ? 'Download receipt'.tr : 'Download invoice'.tr;
    if (widget.compact) {
      return IconButton(
        key: ValueKey('invoice_${widget.ride.id}'),
        tooltip: label,
        onPressed: _busy ? null : _go,
        icon: _busy
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.download_rounded),
      );
    }
    return OutlinedButton.icon(
      key: const ValueKey('invoice_button'),
      onPressed: _busy ? null : _go,
      icon: _busy
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.picture_as_pdf_rounded),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}
