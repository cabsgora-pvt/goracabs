/// The data on a ride's tax invoice (the PDF from utils/invoice_pdf.dart and
/// the on-screen invoice share one list of fare lines).
///
/// Display only. Every amount comes from the ride record through
/// [TripReceipt] (utils/receipt.dart); nothing here prices or charges a trip.
/// The fare is GST-inclusive: the GST block only splits the invoice total into
/// a taxable value and CGST + SGST at the rate the server sends
/// (GET /app-config → config.company.gstPercent), which never changes a fare.
library;

/// The company the invoice is issued by: GET /app-config → config.company
/// (`{name (or legalName), gstin, address, sac, gstPercent}`, from the admin's
/// Settings → General). Each missing field falls back to what the invoice has
/// always printed — except the GSTIN: none set, none printed, never a made-up
/// one. With no server answer at all the rate is unknown, so no GST split is
/// printed ("Fare inclusive of all applicable taxes").
///
/// [taxInvoice]: the server's word on whether its invoices are tax invoices
/// (`company.taxInvoice`, true only while a GSTIN is set); null from an older
/// server, which does not say. See [TaxInvoice.isTaxInvoice].
class InvoiceCompany {
  final String name;
  final String gstin;
  final String address;
  final String sac;
  final num gstPercent;
  final bool? taxInvoice;

  const InvoiceCompany({
    required this.name,
    required this.gstin,
    required this.address,
    required this.sac,
    required this.gstPercent,
    this.taxInvoice,
  });

  static const fallbackName = 'Gora Cabs & Travels Pvt Ltd';
  static const fallbackAddress = '1st Floor, Nanak Bhavan, Tempo Stand, Airforce Area, Jodhpur, Rajasthan 342011';
  /// Passenger transport services.
  static const fallbackSac = '996412';

  static const fallback = InvoiceCompany(
      name: fallbackName, gstin: '', address: fallbackAddress, sac: fallbackSac, gstPercent: 0);

  static String _s(dynamic v) => v is String ? v.trim() : '';

  factory InvoiceCompany.fromConfig(dynamic company) {
    if (company is! Map) return fallback;
    final r = company['gstPercent'];
    final rate = r is num && r.isFinite && r >= 0 && r <= 28 ? r : 0;
    final legal = _s(company['name']);
    final name = legal.isNotEmpty ? legal : _s(company['legalName']);
    final address = _s(company['address']), sac = _s(company['sac']);
    final t = company['taxInvoice'];
    return InvoiceCompany(
      name: name.isEmpty ? fallbackName : name,
      gstin: _s(company['gstin']).toUpperCase(),
      address: address.isEmpty ? fallbackAddress : address,
      sac: sac.isEmpty ? fallbackSac : sac,
      gstPercent: rate,
      taxInvoice: t is bool ? t : null,
    );
  }
}

/// `taxInvoice` of a ride / invoice payload: true or false when the server
/// says, null when it does not (an older server).
bool? taxInvoiceFlagOf(Object? v) => v is bool ? v : null;

/// A GST-inclusive [total] split into taxable value + CGST + SGST, in paise.
/// CGST and SGST are each half the rate and equal; the taxable value takes the
/// rounding, so the three always add up to the total exactly (and differ from
/// total / (1 + r) by under a paisa).
class GstSplit {
  final num ratePercent;
  final int totalPaise;
  final int taxablePaise;
  final int cgstPaise;
  final int sgstPaise;
  const GstSplit._(this.ratePercent, this.totalPaise, this.taxablePaise, this.cgstPaise, this.sgstPaise);

  /// [totalRupees] is the invoice total (whole rupees, as the ride records it).
  factory GstSplit.inclusive(int totalRupees, num ratePercent) {
    final total = totalRupees * 100;
    if (ratePercent <= 0 || total <= 0) return GstSplit._(ratePercent <= 0 ? 0 : ratePercent, total, total, 0, 0);
    final half = (total * (ratePercent / 2) / (100 + ratePercent)).round();
    return GstSplit._(ratePercent, total, total - 2 * half, half, half);
  }

  /// No rate: the invoice says "Fare inclusive of all applicable taxes".
  bool get hasBreakdown => ratePercent > 0;
  num get halfRate => ratePercent / 2;
}

/// One line of the fare table, as the receipt shows it.
enum InvoiceLineKind {
  /// Adds to the total.
  charge,
  /// Already inside the line above it (shown for transparency).
  included,
  /// Comes off the total (a coupon).
  discount,
}

class InvoiceLine {
  final String label;
  /// Whole rupees, straight from the ride record.
  final int amount;
  final InvoiceLineKind kind;
  /// Shown indented under the line it belongs to (an included part).
  final bool indent;
  const InvoiceLine(this.label, this.amount, {this.kind = InvoiceLineKind.charge, bool? indent})
      : indent = indent ?? kind == InvoiceLineKind.included;

  @override
  String toString() => '$label: ${kind == InvoiceLineKind.discount ? '-' : ''}$amount';
}

/// "GC-20261014-00ABCD": the booking date (IST) and the ride id's last six
/// characters — the same number every time the invoice is opened. Without a
/// date, "GC-00ABCD".
String invoiceNumberFor(String rideId, DateTime? bookedAt) {
  final id = rideId.trim();
  final tail = (id.length > 6 ? id.substring(id.length - 6) : id).toUpperCase();
  if (bookedAt == null) return 'GC-$tail';
  final d = istOf(bookedAt);
  String two(int v) => v.toString().padLeft(2, '0');
  return 'GC-${d.year}${two(d.month)}${two(d.day)}-$tail';
}

/// [t] on the India wall clock (fields read as IST whatever the phone's zone).
DateTime istOf(DateTime t) => t.toUtc().add(const Duration(hours: 5, minutes: 30));

/// "14 Oct 2026, 06:32 PM" in IST.
String invoiceDateTime(DateTime t) {
  final d = istOf(t);
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
  return '${d.day.toString().padLeft(2, '0')} ${m[d.month - 1]} ${d.year}, '
      '${h.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')} ${d.hour >= 12 ? 'PM' : 'AM'}';
}

/// A trip's time on the invoice: "45 min", "1 h", "4 h 22 min" — always
/// English (the tax invoice is), unlike formatMinutes, which follows the
/// app's language.
String invoiceDuration(int minutes) {
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60, m = minutes % 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

/// Paise as Indian money: "1,23,456.70" (no symbol).
String inrAmount(int paise) {
  final neg = paise < 0;
  final p = paise.abs();
  final rupees = (p ~/ 100).toString();
  final frac = (p % 100).toString().padLeft(2, '0');
  String grouped;
  if (rupees.length <= 3) {
    grouped = rupees;
  } else {
    final last3 = rupees.substring(rupees.length - 3);
    var rest = rupees.substring(0, rupees.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    grouped = '${parts.join(',')},$last3';
  }
  return '${neg ? '-' : ''}$grouped.$frac';
}

/// Everything printed on one ride's tax invoice. Deliberately no phone
/// numbers — neither the rider's nor the driver's.
class TaxInvoice {
  final InvoiceCompany company;
  final String invoiceNo;
  /// When the trip was done (else booked); null when the record has no time.
  final DateTime? invoiceDate;
  final String rideId;
  final String riderName;
  final String driverName;
  final String vehicleNumber;
  final String vehicleModel;
  final String vehicleType;
  final String serviceLabel;
  final String pickup;
  final String drop;
  final List<String> stops;
  final double distanceKm;
  final int? durationMin;
  /// The fare lines exactly as the on-screen invoice shows them.
  final List<InvoiceLine> lines;
  final String couponCode;
  final int tip;
  /// The total row as the receipt labels and shows it (e.g. "Amount due").
  final String totalLabel;
  final int totalShown;
  /// The trip's full total (fare − coupon + tolls, or the cancellation fee).
  final int invoiceTotal;
  /// The part of [invoiceTotal] that is not the company's taxable supply: the
  /// tip (it all goes to the driver), tolls and parking (passed through at cost). The
  /// GST split is on the rest.
  final int outsideGst;
  final String paymentLine;
  final String statusLine;
  /// The ride's own `taxInvoice` (GET /rides/:id), which wins over the
  /// company's; null when the ride does not carry it.
  final bool? taxInvoiceFlag;

  const TaxInvoice({
    required this.company,
    required this.invoiceNo,
    required this.invoiceDate,
    required this.rideId,
    required this.riderName,
    required this.driverName,
    required this.vehicleNumber,
    required this.vehicleModel,
    required this.vehicleType,
    required this.serviceLabel,
    required this.pickup,
    required this.drop,
    required this.stops,
    required this.distanceKm,
    required this.durationMin,
    required this.lines,
    required this.couponCode,
    required this.tip,
    required this.totalLabel,
    required this.totalShown,
    required this.invoiceTotal,
    this.outsideGst = 0,
    required this.paymentLine,
    required this.statusLine,
    this.taxInvoiceFlag,
  });

  /// What GST applies to: the total less the tip and tolls.
  int get gstBase => (invoiceTotal - outsideGst).clamp(0, invoiceTotal);

  /// The server's word: the ride's flag, else the company's; null when
  /// neither says.
  bool? get _flag => taxInvoiceFlag ?? company.taxInvoice;

  /// The GST split. None when the server says this is not a tax invoice
  /// (no GSTIN: it sends a 0 rate then too).
  GstSplit get gst => GstSplit.inclusive(gstBase, _flag == false ? 0 : company.gstPercent);

  /// "TAX INVOICE" only when the server says so (`taxInvoice: true`, sent
  /// while the company's GSTIN is set); "RECEIPT", with no GST lines, when it
  /// says false. An older server says nothing: a receipt when there is no GST
  /// to show, else the tax invoice it always printed.
  bool get isTaxInvoice => _flag ?? (gst.cgstPaise + gst.sgstPaise > 0);

  /// The document's title: "TAX INVOICE" or "RECEIPT".
  String get title => isTaxInvoice ? 'TAX INVOICE' : 'RECEIPT';

  /// "Gora-Invoice-GC-20261014-00ABCD.pdf" (a receipt: "Gora-Receipt-…").
  String get fileName =>
      'Gora-${isTaxInvoice ? 'Invoice' : 'Receipt'}-${invoiceNo.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '')}.pdf';
}
