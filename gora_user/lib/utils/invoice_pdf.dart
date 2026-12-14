import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import 'tax_invoice.dart';

/// The ride's tax invoice — or receipt, when Gora issues no tax invoice
/// (TaxInvoice.isTaxInvoice) — as an A4 PDF.
///
/// A paper document: fixed black-on-white, whatever the app theme. Roboto is
/// embedded (assets/fonts) because the PDF standard fonts have no ₹; if a
/// font without U+20B9 is ever swapped in, amounts print "Rs." instead.
class InvoicePdf {
  InvoicePdf._();

  static const regularAsset = 'assets/fonts/Roboto-Regular.ttf';
  static const boldAsset = 'assets/fonts/Roboto-Bold.ttf';

  /// Whether [font] can draw the rupee sign.
  static bool hasRupee(ByteData font) {
    try {
      return TtfParser(font).charToGlyphIndexMap.containsKey(0x20B9);
    } catch (_) {
      return false;
    }
  }

  static Future<Uint8List> build(TaxInvoice inv, {ByteData? regular, ByteData? bold}) async {
    final reg = regular ?? await rootBundle.load(regularAsset);
    final bld = bold ?? await rootBundle.load(boldAsset);
    final rupee = hasRupee(reg) && hasRupee(bld) ? '₹' : 'Rs. ';
    final doc = pw.Document(
      title: '${inv.isTaxInvoice ? 'Tax invoice' : 'Receipt'} ${inv.invoiceNo}',
      author: inv.company.name,
      creator: 'Gora Cabs',
    );
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 40),
      theme: pw.ThemeData.withFont(base: pw.Font.ttf(reg), bold: pw.Font.ttf(bld)),
      footer: (ctx) => pw.Container(
        alignment: pw.Alignment.centerRight,
        margin: const pw.EdgeInsets.only(top: 8),
        child: pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}', style: _small),
      ),
      build: (_) => _body(inv, rupee),
    ));
    return doc.save();
  }

  static const _ink = PdfColor.fromInt(0xFF111827);
  static const _muted = PdfColor.fromInt(0xFF6B7280);
  static const _rule = PdfColor.fromInt(0xFFD1D5DB);
  static const _band = PdfColor.fromInt(0xFFF3F4F6);
  static const _green = PdfColor.fromInt(0xFF15803D);
  static final _small = pw.TextStyle(fontSize: 8.5, color: _muted);
  static final _text = pw.TextStyle(fontSize: 9.5, color: _ink);
  static final _bold = pw.TextStyle(fontSize: 9.5, color: _ink, fontWeight: pw.FontWeight.bold);
  static final _head = pw.TextStyle(fontSize: 8, color: _muted, fontWeight: pw.FontWeight.bold, letterSpacing: 0.6);

  static List<pw.Widget> _body(TaxInvoice inv, String rupee) {
    String money(int paise) => '$rupee${inrAmount(paise)}';
    String rupees(int r) => money(r * 100);
    final c = inv.company;
    final gst = inv.gst;
    final tax = inv.isTaxInvoice;

    pw.Widget kv(String k, String v, {pw.TextStyle? style}) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 3),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.SizedBox(width: 78, child: pw.Text(k, style: _small)),
            pw.Expanded(child: pw.Text(v, style: style ?? _text)),
          ]),
        );
    // Top-level sections are flat (title, then rows) so MultiPage can break a
    // long one across pages; a Column would have to fit on one page.
    List<pw.Widget> flat(String title, List<pw.Widget> children) => [
          pw.Text(title.toUpperCase(), style: _head),
          pw.SizedBox(height: 5),
          ...children,
        ];
    pw.Widget section(String title, List<pw.Widget> children) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(title.toUpperCase(), style: _head),
            pw.SizedBox(height: 5),
            ...children,
          ],
        );

    final vehicle = [inv.vehicleType, inv.vehicleModel].where((s) => s.isNotEmpty).join(' · ');
    final tripRows = <pw.Widget>[
      kv('Service', inv.serviceLabel),
      if (vehicle.isNotEmpty) kv('Vehicle', vehicle),
      if (inv.vehicleNumber.isNotEmpty) kv('Vehicle no.', inv.vehicleNumber),
      if (inv.driverName.isNotEmpty) kv('Driver', inv.driverName),
    ];

    // Fare table: the receipt's own lines, then the total.
    pw.TableRow fareRow(String label, String value, {pw.TextStyle? style, PdfColor? valueColor, bool indent = false}) =>
        pw.TableRow(children: [
          pw.Padding(
            padding: pw.EdgeInsets.fromLTRB(indent ? 16 : 6, 5, 6, 5),
            child: pw.Text(label, style: style ?? (indent ? _small : _text)),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(6, 5, 6, 5),
            child: pw.Text(value, textAlign: pw.TextAlign.right,
                style: (style ?? (indent ? _small : _text)).copyWith(color: valueColor)),
          ),
        ]);
    final fareRows = <pw.TableRow>[
      pw.TableRow(decoration: const pw.BoxDecoration(color: _band), children: [
        pw.Padding(padding: const pw.EdgeInsets.fromLTRB(6, 5, 6, 5), child: pw.Text('DESCRIPTION', style: _head)),
        pw.Padding(padding: const pw.EdgeInsets.fromLTRB(6, 5, 6, 5),
            child: pw.Text('AMOUNT', style: _head, textAlign: pw.TextAlign.right)),
      ]),
      for (final l in inv.lines)
        switch (l.kind) {
          InvoiceLineKind.included => fareRow(l.label, rupees(l.amount), indent: true),
          InvoiceLineKind.discount => fareRow(l.label, '-${rupees(l.amount)}', valueColor: _green),
          InvoiceLineKind.charge => fareRow(l.label, rupees(l.amount)),
        },
      fareRow(inv.totalLabel, rupees(inv.totalShown), style: _bold.copyWith(fontSize: 11)),
      if (inv.totalShown != inv.invoiceTotal) fareRow('Invoice total', rupees(inv.invoiceTotal), style: _bold),
    ];

    final gstBlock = gst.hasBreakdown
        ? pw.Table(
            border: pw.TableBorder.all(color: _rule, width: 0.6),
            columnWidths: const {0: pw.FlexColumnWidth(3), 1: pw.FlexColumnWidth(2)},
            children: [
              fareRow('SAC ${c.sac} · Passenger transport · Taxable value', money(gst.taxablePaise)),
              fareRow('CGST @ ${_pct(gst.halfRate)}%', money(gst.cgstPaise)),
              fareRow('SGST @ ${_pct(gst.halfRate)}%', money(gst.sgstPaise)),
              fareRow('Ride fare (GST ${_pct(gst.ratePercent)}% included)', money(gst.totalPaise), style: _bold),
              if (inv.outsideGst > 0) ...[
                fareRow('Tip, tolls & parking (not subject to GST)', money(inv.outsideGst * 100)),
                fareRow('Invoice total', money(inv.invoiceTotal * 100), style: _bold),
              ],
            ],
          )
        : pw.Container(
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(border: pw.Border.all(color: _rule, width: 0.6)),
            child: pw.Text('SAC ${c.sac} · Passenger transport. Fare inclusive of all applicable taxes.', style: _text),
          );

    return [
      // ── Header: who issues it, and the invoice's number / date ──
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text(c.name, style: _bold.copyWith(fontSize: 15)),
            pw.SizedBox(height: 3),
            pw.Text(c.address, style: _small),
            // A receipt carries no GST lines, the GSTIN included (C2).
            if (tax && c.gstin.isNotEmpty) ...[
              pw.SizedBox(height: 3),
              pw.Text('GSTIN: ${c.gstin}', style: _bold),
            ],
            if (tax) ...[
              pw.SizedBox(height: 2),
              pw.Text('Details of ECO under GST', style: _small),
            ],
          ]),
        ),
        pw.SizedBox(width: 16),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text(inv.title, style: _bold.copyWith(fontSize: 17, letterSpacing: 1)),
          pw.SizedBox(height: 6),
          pw.Text('${tax ? 'Invoice' : 'Receipt'} no. ${inv.invoiceNo}', style: _bold),
          if (inv.invoiceDate != null)
            pw.Text('${tax ? 'Invoice date' : 'Date'} ${invoiceDateTime(inv.invoiceDate!)}', style: _text),
          if (inv.rideId.isNotEmpty) pw.Text('Ride ID ${inv.rideId}', style: _small),
        ]),
      ]),
      pw.Divider(color: _rule, height: 22, thickness: 0.8),

      // ── Billed to | Trip ──
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(child: section('Billed to', [
          kv('Name', inv.riderName.isEmpty ? '—' : inv.riderName, style: _bold),
          kv('Payment', inv.paymentLine),
          if (inv.statusLine.isNotEmpty) kv('Status', inv.statusLine),
        ])),
        pw.SizedBox(width: 20),
        pw.Expanded(child: section('Trip', tripRows)),
      ]),
      pw.SizedBox(height: 14),

      // ── Route ──
      ...flat('Route', [
        kv('Pickup', inv.pickup.isEmpty ? '—' : inv.pickup),
        for (final (i, s) in inv.stops.indexed) kv('Stop ${i + 1}', s),
        if (inv.drop.isNotEmpty) kv('Drop', inv.drop),
        if (inv.distanceKm > 0) kv('Distance', '${inv.distanceKm.toStringAsFixed(1)} km'),
        if ((inv.durationMin ?? 0) > 0) kv('Time', invoiceDuration(inv.durationMin!)),
      ]),
      pw.SizedBox(height: 14),

      // ── Fare ──
      ...flat('Fare', [
        pw.Table(
          border: pw.TableBorder(
            horizontalInside: const pw.BorderSide(color: _rule, width: 0.5),
            top: const pw.BorderSide(color: _rule, width: 0.6),
            bottom: const pw.BorderSide(color: _rule, width: 0.6),
          ),
          columnWidths: const {0: pw.FlexColumnWidth(3), 1: pw.FlexColumnWidth(2)},
          children: fareRows,
        ),
        if (inv.couponCode.isNotEmpty) ...[
          pw.SizedBox(height: 4),
          pw.Text('Coupon applied: ${inv.couponCode}', style: _small),
        ],
      ]),
      pw.SizedBox(height: 14),

      // ── GST (fare is GST-inclusive); a receipt has no GST lines ──
      if (tax) ...[
        ...flat('GST', [gstBlock]),
        pw.SizedBox(height: 18),
      ] else
        pw.SizedBox(height: 4),
      pw.Text('This is a computer-generated ${tax ? 'invoice' : 'receipt'} and needs no signature.', style: _small),
    ];
  }

  static String _pct(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');

  // ── Save + share ──────────────────────────────────────────────────────

  /// Where the PDF is written (the app documents folder). Replaceable in tests.
  static Future<Directory> Function() directory = getApplicationDocumentsDirectory;

  /// Opens the share sheet for the saved file (Files / Downloads / WhatsApp…).
  /// Replaceable in tests, where the native plugin does not exist.
  static Future<void> Function(String path, String subject) share = _share;

  static Future<void> _share(String path, String subject) async {
    await Share.shareXFiles([XFile(path, mimeType: 'application/pdf')], subject: subject, text: subject);
  }

  /// What the invoice screen's "Download PDF" runs ([saveAndShare]);
  /// replaceable in tests to see the invoice the screen built.
  static Future<void> Function(TaxInvoice inv) download = saveAndShare;

  /// Builds the PDF, saves it as [TaxInvoice.fileName] and opens the share
  /// sheet. Returns the saved file.
  static Future<File> saveAndShare(TaxInvoice inv) async {
    final bytes = await build(inv);
    final dir = await directory();
    final file = File('${dir.path}${Platform.pathSeparator}${inv.fileName}');
    await file.writeAsBytes(bytes, flush: true);
    await share(file.path, 'Gora Cabs ${inv.isTaxInvoice ? 'tax invoice' : 'receipt'} ${inv.invoiceNo}');
    return file;
  }
}
