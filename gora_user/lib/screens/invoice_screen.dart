import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../utils/invoice_pdf.dart';
import '../utils/receipt.dart';
import '../utils/share_origin.dart';
import '../utils/tax_invoice.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'home_screen.dart';

/// Invoice for one real ride.
///
/// [ride] is the summary map the ride-history screen already built from
/// GET /rides/user (keys: id, from, to, date, driver, vehicle, distance,
/// paymentMode, total, ...). The full record is then fetched from
/// GET /rides/:id (rider bearer token) for the fields the summary lacks —
/// rider name, completion time, waiting charge, final amounts. Until that
/// arrives, or if it fails, the summary is rendered on its own.
///
/// Display only: every amount here is read from the ride record; nothing is
/// recomputed or charged.
///
/// "Download PDF" saves the same invoice as a GST tax invoice
/// (utils/invoice_pdf.dart) — the same fare lines ([_lines]) plus the
/// company's GSTIN and the GST-inclusive split at the server's rate
/// (GET /app-config → config.company) — and opens the share sheet. When the
/// server says Gora issues no tax invoice (`taxInvoice: false`: no GSTIN), it
/// is a "Receipt" instead, with no GST lines (TaxInvoice.isTaxInvoice).
class InvoiceScreen extends StatefulWidget {
  final Map<String, dynamic> ride;

  const InvoiceScreen({super.key, required this.ride});

  @override
  State<InvoiceScreen> createState() => _InvoiceScreenState();
}

class _InvoiceScreenState extends State<InvoiceScreen> {
  Map<String, dynamic>? _full;
  bool _loading = true;
  // Who issues the invoice (admin Settings → General); the old printed text
  // until the server answers.
  InvoiceCompany _company = InvoiceCompany.fallback;
  bool _makingPdf = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadCompany();
  }

  Future<InvoiceCompany> _loadCompany() async {
    try {
      final cfg = await ApiService.getAppConfig();
      final c = InvoiceCompany.fromConfig(cfg['company']);
      if (mounted) setState(() => _company = c);
      return c;
    } catch (_) {
      return _company;
    }
  }

  Future<void> _load() async {
    final id = (widget.ride['id'] ?? '').toString();
    if (id.isEmpty) {
      setState(() => _loading = false);
      return;
    }
    try {
      final res = await ApiService.getRide(id);
      if (!mounted) return;
      setState(() {
        if (res['error'] == null && res['_id'] != null) _full = res;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Map<String, dynamic> get _s => widget.ride;
  Map<String, dynamic> get _f => _full ?? const {};

  int _n(dynamic v) => (v as num?)?.round() ?? 0;
  double _d(dynamic v) => (v as num?)?.toDouble() ?? 0;
  String _str(dynamic v) => (v ?? '').toString().trim();

  /// First non-empty value: full record first, then the history summary.
  String _pick(String fullKey, String summaryKey) {
    final a = _str(_f[fullKey]);
    return a.isNotEmpty ? a : _str(_s[summaryKey]);
  }

  num _num(String fullKey, String summaryKey) =>
      (_f[fullKey] as num?) ?? (_s[summaryKey] as num?) ?? 0;

  String get _service => _pick('service', 'service').isEmpty ? 'taxi' : _pick('service', 'service');

  String get _riderName {
    final r = _f['rider'];
    final fromRider = r is Map ? _str(r['name']) : '';
    return fromRider.isNotEmpty ? fromRider : _pick('riderName', 'riderName');
  }

  String get _vehicleModel {
    final d = _f['driver'];
    return d is Map ? _str(d['vehicleModel']) : _str(_s['driverVehicleModel']);
  }

  String get _vehicleNumber {
    final d = _f['driver'];
    return d is Map ? _str(d['vehicleNumber']) : _str(_s['driverVehicleNumber']);
  }

  /// When it was booked (the invoice number's date: the same on every open).
  DateTime? get _bookedAt => DateTime.tryParse(_pick('createdAt', 'createdAt'));

  /// When the trip was done, else booked (the invoice date).
  DateTime? get _doneAt => DateTime.tryParse(_str(_f['completedAt'])) ?? _bookedAt;

  /// The trip's time: start to finish when both are recorded, else the hours
  /// a rental ran, else the route's estimate.
  int? get _durationMin {
    final start = DateTime.tryParse(_str(_f['startedAt'] ?? _f['rentalStartedAt'] ?? _f['hireStartedAt']));
    final end = DateTime.tryParse(_str(_f['completedAt']));
    if (start != null && end != null && end.isAfter(start)) return end.difference(start).inMinutes;
    final hrs = _d(_f['actualHours'] ?? _s['actualHours']);
    if (_service == 'rental' && hrs > 0) return (hrs * 60).round();
    final est = _n(_num('duration', 'duration'));
    return est > 0 ? est : null;
  }

  String get _driverName {
    final d = _f['driver'];
    final fromDriver = d is Map ? _str(d['name']) : '';
    if (fromDriver.isNotEmpty) return fromDriver;
    final s = _str(_s['driver']);
    return s == '—' ? '' : s;
  }

  String get _vehicleLine => [_vehicleModel, _vehicleNumber].where((x) => x.isNotEmpty).join(' • ');

  String _fmt(String iso) {
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '';
    final ap = d.hour >= 12 ? 'PM' : 'AM';
    final hh = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}, '
        '${hh.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')} $ap';
  }

  /// Trip date: completion time when known, else booking time.
  String get _tripDate {
    final done = _fmt(_str(_f['completedAt']));
    if (done.isNotEmpty) return done;
    final created = _fmt(_str(_f['createdAt']));
    return created.isNotEmpty ? created : _str(_s['date']);
  }

  /// Distance actually covered where the service records it, else the route distance.
  double get _distanceKm {
    if (_service == 'rental' && _d(_f['actualKm'] ?? _s['actualKm']) > 0) return _d(_f['actualKm'] ?? _s['actualKm']);
    if (_service == 'delivery' && _d(_f['deliveryDistance']) > 0) return _d(_f['deliveryDistance']);
    if (_service == 'outstation' && _d(_f['actualDistance']) > 0) return _d(_f['actualDistance']);
    return _d(_num('distance', 'distance'));
  }

  // ── Amounts (read from the record, never recomputed into a charge) ──
  // Mirrors how /rides/:id/complete records totalFare: the service's final
  // amount (or the booked fare) + multi-stop waiting + tip.
  int get _billable {
    final svcFinal = _service == 'rental'
        ? _n(_f['finalFare'] ?? _s['finalFare'])
        : _service == 'hire_driver'
            ? _n(_f['hireFinalFare'] ?? _s['hireFinalFare'])
            : _service == 'delivery'
                ? _n(_f['deliveryFinalFare'])
                : 0;
    return svcFinal > 0 ? svcFinal : _n(_num('fare', 'baseFare'));
  }

  /// The receipt over the history row and the full record (record wins).
  /// Same rules as the trip detail screen (utils/receipt.dart): coupon off,
  /// tolls added, a cancelled trip owes its cancellation fee.
  TripReceipt get _receipt => TripReceipt.from({..._s, ..._f});

  int get _waiting => _n(_f['waitingChargeTotal'] ?? _s['waitingChargeTotal']);
  int get _tip => _n(_num('tip', 'tip'));
  int get _tolls => _service == 'outstation' ? _n(_num('tollCharge', 'tollCharge')) : 0;

  int get _total => _receipt.totalValue;

  // ── Labels ──
  // The screen and the shared text are in the app's language; the tax
  // invoice PDF is always English (english: true), from the same figures.

  String _totalLabelIn({bool english = false}) => _receipt.totalLabel(unknown: 'Total Amount', english: english);
  String get _totalLabel => _totalLabelIn();

  String get _rideId => _pick('_id', 'id');

  String _serviceLabelIn({bool english = false}) {
    String t(String s) => localized(s, english: english);
    switch (_service) {
      case 'rental': return t('Rental');
      case 'outstation': return t('Outstation');
      case 'hire_driver': return t('Hire Driver');
      case 'delivery': return t('Parcel Delivery');
      default: return t('Ride');
    }
  }
  String get _serviceLabel => _serviceLabelIn();

  /// The vehicle type the record names (as the admin named it), or "Driver
  /// only" for a hire without one.
  String _vehicleTypeIn({bool english = false}) {
    final v = _pick('vehicleType', 'vehicle');
    return v.isNotEmpty ? v : (_service == 'hire_driver' ? localized('Driver only', english: english) : '');
  }
  String get _vehicleType => _vehicleTypeIn();

  String get _paymentMode {
    final p = _pick('paymentMode', 'paymentMode');
    return p.isEmpty ? 'CASH' : p.toUpperCase();
  }

  /// "CASH", or "CASH · Paid" / "WALLET · Pending" when the record says.
  String _paymentLineIn({bool english = false}) =>
      TripReceipt.paymentLine(_paymentMode, _receipt.paymentStatus, english: english);
  String get _paymentLine => _paymentLineIn();

  String get _status =>_str(_f['status']).isNotEmpty ? _str(_f['status']) : _str(_s['status']).toLowerCase();

  /// "Cancelled" for 'cancelled' (the record's status, capitalised), in the
  /// app's language or in English.
  String _statusTextIn({bool english = false}) {
    if (_status.isEmpty) return '';
    final capitalised = _status[0].toUpperCase() + _status.substring(1);
    return localized(capitalised, english: english);
  }

  /// The fare lines, in the order the screen (and the PDF) shows them.
  List<InvoiceLine> get _lines => _linesIn();

  List<InvoiceLine> _linesIn({bool english = false}) {
    String t(String s, [Map<String, Object?> args = const {}]) => localized(s, english: english, args: args);
    final r = _receipt;
    final vehicle = _vehicleTypeIn(english: english);
    return [
      InvoiceLine(
          '${_serviceLabelIn(english: english)}${vehicle.isNotEmpty ? ' ($vehicle)' : ''}'
          '${_distanceKm > 0 ? ' · ${t('{km} km', {'km': _distanceKm.toStringAsFixed(1)})}' : ''}',
          _billable),
      ..._includedLines(english: english),
      if (_waiting > 0) InvoiceLine(t('Waiting charge'), _waiting),
      if (r.extraKmCharge > 0) InvoiceLine(r.extraKmLabel(english: english), r.extraKmCharge),
      if (_tip > 0) InvoiceLine(t('Tip'), _tip),
      if (_tolls > 0) InvoiceLine(t('Tolls (paid to driver)'), _tolls),
      if (r.autoToll > 0) InvoiceLine(t('Toll charges'), r.autoToll),
      if (r.parking > 0) InvoiceLine(r.parkingLabel(english: english), r.parking),
      if (r.couponOff > 0)
        InvoiceLine(r.couponCode.isEmpty ? t('Coupon') : t('Coupon ({code})', {'code': r.couponCode}), r.couponOff,
            kind: InvoiceLineKind.discount)
      else if (r.couponDiscount > 0)
        // A rental's fare already has the coupon off.
        InvoiceLine(r.couponCode.isEmpty ? t('incl. coupon') : t('incl. coupon ({code})', {'code': r.couponCode}),
            r.couponDiscount, kind: InvoiceLineKind.included, indent: false),
      if (r.isCancelled && r.cancellationFee > 0) InvoiceLine(t('Cancellation fee'), r.cancellationFee),
    ];
  }

  /// Components already contained in the main fare line (shown for
  /// transparency, not added again).
  List<InvoiceLine> _includedLines({bool english = false}) {
    String t(String s) => localized(s, english: english);
    final rows = <InvoiceLine>[];
    void incl(String label, int amount) {
      if (amount > 0) rows.add(InvoiceLine(label, amount, kind: InvoiceLineKind.included));
    }
    if (_service == 'rental') {
      incl(t('incl. extra hours'), _n(_f['extraHoursCharge'] ?? _s['extraHoursCharge']));
      incl(t('incl. extra km'), _n(_f['extraKmCharge'] ?? _s['extraKmCharge']));
      incl(t('incl. night charge'), _n(_f['nightChargeRental'] ?? _s['nightChargeRental']));
    } else if (_service == 'outstation') {
      incl(t('incl. night halt'), _n(_f['nightHaltCharge'] ?? _s['nightHaltCharge']));
      incl(t('incl. empty return'), _n(_f['emptyReturnCharge'] ?? _s['emptyReturnCharge']));
    } else if (_service == 'hire_driver') {
      // All inside hireFinalFare (the line above) and inside GST like the rest
      // of the fare: never added again, never moved to outsideGst.
      incl(t('incl. extra hours'), _n(_f['hireExtraCharge'] ?? _s['hireExtraCharge']));
      incl(t('incl. night charge'), _n(_f['hireNightCharge'] ?? _s['hireNightCharge']));
      incl(t('incl. food allowance'), _n(_f['hireFoodCharge'] ?? _s['hireFoodCharge']));
      incl(t('incl. overnight stay'), _n(_f['hireOvernightCharge'] ?? _s['hireOvernightCharge']));
    }
    return rows;
  }

  /// The tax invoice for this ride, from the same figures as the screen —
  /// with every label in English, whatever the app's language.
  TaxInvoice _taxInvoice(InvoiceCompany company) {
    final r = _receipt;
    final cancelled = r.cancellationLineIn(english: true);
    final status = _status.isNotEmpty && _status != 'completed'
        ? '${_statusTextIn(english: true)}'
            '${r.isCancelled && cancelled.isNotEmpty ? ' · $cancelled' : ''}'
        : '';
    return TaxInvoice(
      company: company,
      invoiceNo: invoiceNumberFor(_rideId, _bookedAt),
      invoiceDate: _doneAt,
      rideId: _rideId,
      riderName: _riderName,
      driverName: _driverName,
      vehicleNumber: _vehicleNumber,
      vehicleModel: _vehicleModel,
      vehicleType: _vehicleTypeIn(english: true),
      serviceLabel: _serviceLabelIn(english: true),
      pickup: _pick('pickupAddress', 'from'),
      drop: _pick('dropAddress', 'to'),
      stops: r.stops,
      distanceKm: _distanceKm,
      durationMin: _durationMin,
      lines: _linesIn(english: true),
      couponCode: r.couponCode,
      tip: _tip,
      totalLabel: _totalLabelIn(english: true),
      totalShown: _total,
      invoiceTotal: r.total,
      // Tip (the driver's), tolls and parking (at cost) are outside GST.
      outsideGst: r.isCancelled ? 0 : r.tip + r.tolls + r.autoToll + r.parking,
      paymentLine: _paymentLineIn(english: true),
      statusLine: status,
      taxInvoiceFlag: taxInvoiceFlagOf(_f['taxInvoice'] ?? _s['taxInvoice']),
    );
  }

  /// A tax invoice, or (the server says no GSTIN) a receipt.
  bool get _isTaxInvoice => _taxInvoice(_company).isTaxInvoice;

  Future<void> _downloadPdf() async {
    if (_makingPdf) return;
    setState(() => _makingPdf = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final company = await _loadCompany();
      if (!mounted) return;
      await InvoicePdf.download(_taxInvoice(company));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text('Could not create the invoice PDF. Please try again.'.tr)));
    } finally {
      if (mounted) setState(() => _makingPdf = false);
    }
  }

  /// The invoice as text for the share sheet (in the app's language).
  String _receiptText() {
    final lines = <String>[
      if (_isTaxInvoice) ...[
        'Gora Cabs — {service} invoice'.trf({'service': _serviceLabel}),
        if (_rideId.isNotEmpty) 'Invoice no: {no}'.trf({'no': invoiceNumberFor(_rideId, _bookedAt)}),
      ] else ...[
        'Gora Cabs — {service} receipt'.trf({'service': _serviceLabel}),
        if (_rideId.isNotEmpty) 'Receipt no: {no}'.trf({'no': invoiceNumberFor(_rideId, _bookedAt)}),
      ],
      if (_rideId.isNotEmpty) 'Ride ID: {id}'.trf({'id': _rideId}),
      if (_tripDate.isNotEmpty) 'Date: {date}'.trf({'date': _tripDate}),
      if (_riderName.isNotEmpty) 'Rider: {name}'.trf({'name': _riderName}),
      '',
      'From: {address}'.trf({'address': _pick('pickupAddress', 'from')}),
      if (_service != 'hire_driver' || _pick('dropAddress', 'to').isNotEmpty)
        'To: {address}'.trf({'address': _pick('dropAddress', 'to')}),
      if (_vehicleType.isNotEmpty)
        'Vehicle: {vehicle}'.trf({'vehicle': '$_vehicleType${_vehicleLine.isNotEmpty ? ' ($_vehicleLine)' : ''}'}),
      if (_driverName.isNotEmpty) 'Driver: {name}'.trf({'name': _driverName}),
      if (_distanceKm > 0) 'Distance: {km} km'.trf({'km': _distanceKm.toStringAsFixed(1)}),
      for (final (i, s) in _receipt.stops.indexed) 'Stop {n}: {address}'.trf({'n': i + 1, 'address': s}),
      if (_receipt.isCancelled) _receipt.cancellationLine,
      '',
      if (_waiting > 0) 'Waiting charge: ₹{n}'.trf({'n': _waiting}),
      if (_receipt.extraKmCharge > 0) '${_receipt.extraKmLabel()}: ₹${_receipt.extraKmCharge}',
      if (_receipt.couponOff > 0) 'Coupon: -₹{n}'.trf({'n': _receipt.couponOff}),
      '$_totalLabel: ₹$_total',
      'Payment: {payment}'.trf({'payment': _paymentLine}),
    ];
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final drop = _pick('dropAddress', 'to');
    final small = RideUi.caption(context, size: 13);
    final tax = _isTaxInvoice;
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      body: Column(
        children: [
          ServiceBackBar(
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                key: const ValueKey('invoice-pdf-icon'),
                tooltip: 'Download PDF'.tr,
                onPressed: _loading || _makingPdf ? null : _downloadPdf,
                icon: Icon(Icons.picture_as_pdf_outlined, color: RideUi.ink(context)),
              ),
              IconButton(
                key: const ValueKey('invoice-share-text'),
                tooltip: 'Share invoice'.tr,
                onPressed: _loading
                    ? null
                    : () => Share.share(_receiptText(),
                        subject: _isTaxInvoice ? 'Your Gora Cabs invoice'.tr : 'Your Gora Cabs receipt'.tr,
                        sharePositionOrigin: shareOriginOf(context)),
                icon: Icon(Icons.share_outlined, color: RideUi.ink(context)),
              ),
            ]),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                ServiceTitle(
                  key: const ValueKey('invoice-title'),
                  title: tax ? 'Invoice'.tr : 'Receipt'.tr,
                  subtitle: tax
                      ? 'Gora-Cabs Invoice · {service}'.trf({'service': _serviceLabel})
                      : 'Gora-Cabs Receipt · {service}'.trf({'service': _serviceLabel}),
                ),

                // ── Trip summary card ──
                RideTile(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (_riderName.isNotEmpty) ...[
                      Text(_riderName.toUpperCase(), style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
                      const SizedBox(height: 10),
                    ],
                    TripRouteSummary(pickup: _pick('pickupAddress', 'from'), drop: drop.isEmpty ? null : drop, maxLines: 3, fontSize: 13.5),
                    for (final (i, s) in _receipt.stops.indexed)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('Stop {n}: {address}'.trf({'n': i + 1, 'address': s}),
                            maxLines: 2, overflow: TextOverflow.ellipsis, style: small),
                      ),
                    const RideDivider(vertical: 12),
                    if (_rideId.isNotEmpty) Text('Ride ID: {id}'.trf({'id': _rideId}), style: small),
                    if (_tripDate.isNotEmpty) Text('Date: {date}'.trf({'date': _tripDate}), style: small),
                    Text('Payment: {payment}'.trf({'payment': _paymentLine}), style: small),
                    if (_status.isNotEmpty && _status != 'completed')
                      Text('Status: {status}'.trf({'status': _statusTextIn()}),
                          style: small.copyWith(
                              color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309),
                              fontWeight: FontWeight.w700)),
                    if (_receipt.isCancelled && _receipt.cancellationLine.isNotEmpty)
                      Text(_receipt.cancellationLine, style: small),
                    if (_driverName.isNotEmpty || _vehicleLine.isNotEmpty) ...[
                      const RideDivider(vertical: 12),
                      Row(children: [
                        Icon(Icons.person_outline, size: 20, color: RideUi.ink(context)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            if (_driverName.isNotEmpty)
                              Text('Driver: {name}'.trf({'name': _driverName}), style: RideUi.body(context, size: 13.5, weight: FontWeight.w700)),
                            if (_vehicleLine.isNotEmpty) Text(_vehicleLine, style: small),
                          ]),
                        ),
                      ]),
                    ],
                  ]),
                ),

                // ── Fare ──
                ServiceSection('Fare'.tr, top: 20),
                for (final l in _lines) _lineRow(l),
                const RideDivider(vertical: 8),
                Row(children: [
                  Expanded(child: Text(_totalLabel, style: RideUi.body(context, size: 17, weight: FontWeight.w800))),
                  Text('₹$_total', style: RideUi.body(context, size: 20, weight: FontWeight.w900)),
                ]),

                const SizedBox(height: 40),
                if (tax) ...[
                  Text('Details of ECO under GST:'.tr, textAlign: TextAlign.center, style: RideUi.caption(context, size: 11)),
                  const SizedBox(height: 4),
                ],
                Text(
                  '${_company.name}, ${_company.address}',
                  style: RideUi.caption(context, size: 10.5),
                  textAlign: TextAlign.center,
                ),
                if (tax && _company.gstin.isNotEmpty)
                  Text('GSTIN: ${_company.gstin}', style: RideUi.caption(context, size: 10.5), textAlign: TextAlign.center),
              ],
            ),
          ),
          PrimaryCtaBar(
            top: OutlinedButton.icon(
              key: const ValueKey('invoice-download-pdf'),
              onPressed: _loading || _makingPdf ? null : _downloadPdf,
              icon: _makingPdf
                  ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: RideUi.ink(context)))
                  : Icon(Icons.download_rounded, color: RideUi.ink(context)),
              label: Text(_makingPdf ? 'Preparing PDF…'.tr : 'Download PDF'.tr,
                  style: RideUi.body(context, size: 15, weight: FontWeight.w700)),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                side: BorderSide(color: RideUi.divider(context)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
            label: 'Go Home'.tr,
            onPressed: () {
              Navigator.pushAndRemoveUntil(
                context,
                MaterialPageRoute(builder: (context) => const HomeScreen()),
                (route) => false,
              );
            },
          ),
        ],
      ),
    );
  }

  /// One fare line, styled as before: included parts indented and grey, a
  /// coupon green with a minus.
  Widget _lineRow(InvoiceLine l) {
    switch (l.kind) {
      case InvoiceLineKind.discount:
        return SummaryRow(l.label, '-₹${l.amount}', valueColor: const Color(0xFF15803D));
      case InvoiceLineKind.included:
        final row = SummaryRow(l.label, '₹${l.amount}', valueColor: RideUi.muted(context));
        return l.indent ? Padding(padding: const EdgeInsets.only(left: 12), child: row) : row;
      case InvoiceLineKind.charge:
        return SummaryRow(l.label, '₹${l.amount}');
    }
  }
}
