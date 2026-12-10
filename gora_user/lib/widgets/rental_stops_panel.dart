import 'dart:async';
import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../l10n/l10n.dart';
import 'ride_ui/ride_tokens.dart';
import 'ride_ui/service_form.dart' show SearchStatusLine;

/// Destinations a rider adds while a rental is under way.
///
/// A rental has no fixed drop: the rider tells the driver where to go next as
/// the day goes on. This lived in the rental booking screen's sheet; it moved
/// here with the rest of rental tracking so it was not lost in the move.
///
/// The list is always the server's (`rentalStops` on the polled ride), so what
/// the rider sees is what the driver was sent. [onAdded] asks the ride screen to
/// poll straight away rather than waiting up to 3s for the new stop to appear.
class RentalStopsPanel extends StatefulWidget {
  final String rideId;
  final Map<String, dynamic> ride;
  final VoidCallback onAdded;
  const RentalStopsPanel({
    super.key,
    required this.rideId,
    required this.ride,
    required this.onAdded,
  });

  @override
  State<RentalStopsPanel> createState() => _RentalStopsPanelState();
}

class _RentalStopsPanelState extends State<RentalStopsPanel> {
  bool _adding = false;

  List<Map<String, dynamic>> get _stops =>
      ((widget.ride['rentalStops'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

  Future<void> _add(String address, double lat, double lng) async {
    if (_adding) return;
    setState(() => _adding = true);
    final messenger = ScaffoldMessenger.of(context);
    // The booking screen's version reported success whatever the server said.
    // An error ANSWER (401, 400) comes back as {error}; no answer at all (no
    // network, a timeout) makes post() throw, which left the button spinning
    // for good. Both now end here, with the reason and a Retry.
    final res = await ApiService.orOffline(() => ApiService.rentalAction(
        widget.rideId, {'action': 'addStop', 'address': address, 'lat': lat, 'lng': lng}));
    if (!mounted) return;
    setState(() => _adding = false);
    final error = res['error'];
    final String text;
    if (error == null) {
      text = 'Destination added — driver notified'.tr;
    } else if (res['offline'] == true) {
      text = ApiService.offlineMessage.tr;
    } else {
      text = 'Could not add destination: {error}'.trf({'error': error});
    }
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      key: ValueKey(error == null ? 'stop-added' : 'stop-failed'),
      content: Text(text),
      backgroundColor: error == null ? Colors.green : Colors.red,
      action: error == null
          ? null
          : SnackBarAction(label: 'Retry'.tr, textColor: Colors.white, onPressed: () => _add(address, lat, lng)),
      persist: false,
      duration: Duration(seconds: error == null ? 4 : 8),
    ));
    // No answer may still mean the stop arrived: the ride is read again, so a
    // stop that did get through shows up before the rider retries it.
    if (error == null || res['offline'] == true) widget.onAdded();
  }

  void _openSearch() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      // cardColor, not white: in dark mode the search text was white on white.
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      // Biased towards the rental's pickup: the next stop is usually nearby.
      builder: (_) => _PlaceSearchSheet(
        onPicked: _add,
        biasLat: ApiService.toDoubleOrNull(widget.ride['pickupLat']),
        biasLng: ApiService.toDoubleOrNull(widget.ride['pickupLng']),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stops = _stops;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: RideUi.divider(context)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.route, size: 18, color: RideUi.accent(context)),
          const SizedBox(width: 8),
          // Heading colour: left unset it took the theme's grey body text.
          Expanded(child: Text('Where to next?'.tr,
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: RideUi.ink(context)))),
          Text('{n} added'.trf({'n': stops.length}), style: TextStyle(fontSize: 11, color: RideUi.muted(context))),
        ]),
        for (final (i, s) in stops.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 10 : 6),
            child: Row(children: [
              CircleAvatar(
                radius: 11,
                backgroundColor: AppTheme.primaryBlue,
                child: Text('${i + 1}',
                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text((s['address'] ?? '').toString(),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: RideUi.ink(context)))),
            ]),
          ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _adding ? null : _openSearch,
            icon: _adding
                ? SizedBox(width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: RideUi.accent(context)))
                : const Icon(Icons.add_location_alt_outlined, size: 18),
            label: Text(stops.isEmpty ? 'Add destination'.tr : 'Add another destination'.tr),
            style: OutlinedButton.styleFrom(
              foregroundColor: RideUi.accent(context),
              side: BorderSide(color: RideUi.accent(context)),
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Place search: type, pick a suggestion, resolve it to coordinates.
class _PlaceSearchSheet extends StatefulWidget {
  final Future<void> Function(String address, double lat, double lng) onPicked;
  final double? biasLat, biasLng;
  const _PlaceSearchSheet({required this.onPicked, this.biasLat, this.biasLng});

  @override
  State<_PlaceSearchSheet> createState() => _PlaceSearchSheetState();
}

class _PlaceSearchSheetState extends State<_PlaceSearchSheet> {
  final _ctrl = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _suggestions = const [];
  // The query a result belongs to, so a slow answer for "Ahm" cannot replace
  // the suggestions already showing for "Ahmedabad airport".
  String _latestQuery = '';
  // One Places session for this sheet's search (ends with the pick).
  final PlacesSession _places = PlacesSession();
  bool _searching = false;
  String? _problem;
  String _searched = '';

  @override
  void dispose() {
    // The booking screen's version leaked both: the controller was never
    // disposed and a pending debounce fired into a closed sheet.
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    _latestQuery = q;
    if (q.trim().length < 2) {
      setState(() { _suggestions = const []; _searching = false; _problem = null; _searched = ''; });
      return;
    }
    setState(() { _searching = true; _problem = null; });
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final r = await ApiService.placesSearch(q,
          lat: widget.biasLat, lng: widget.biasLng, sessionToken: _places.token);
      if (mounted && q == _latestQuery) {
        setState(() { _suggestions = r.predictions; _searching = false; _problem = r.problem; _searched = q.trim(); });
      }
    });
  }

  Future<void> _pick(Map<String, dynamic> s) async {
    final details = await ApiService.placeDetails((s['placeId'] ?? '').toString(), sessionToken: _places.token);
    _places.renew();
    if (!mounted) return;
    if (details == null || details['lat'] == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not find that place. Try another.'.tr)));
      return;
    }
    Navigator.pop(context);
    await widget.onPicked(
      (details['address'] ?? s['description'] ?? '').toString(),
      (details['lat'] as num).toDouble(),
      (details['lng'] as num).toDouble(),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(left: 16, right: 16, top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Add destination'.tr, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
      const SizedBox(height: 4),
      Text('Your driver will be notified of the new stop'.tr,
        style: TextStyle(fontSize: 12, color: RideUi.muted(context))),
      const SizedBox(height: 14),
      TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: InputDecoration(
          hintText: 'Search a place'.tr,
          prefixIcon: const Icon(Icons.search),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onChanged: _onChanged,
      ),
      const SizedBox(height: 8),
      if (_suggestions.isEmpty && _searching)
        const SearchStatusLine(searching: true)
      else if (_suggestions.isEmpty && (_problem != null || _searched.isNotEmpty))
        SearchStatusLine(message: _problem ?? 'No places found for "{q}"'.trf({'q': _searched})),
      for (final s in _suggestions.take(6))
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.location_on_outlined, color: RideUi.accent(context)),
          title: Text((s['description'] ?? '').toString(),
            maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: RideUi.ink(context))),
          onTap: () => _pick(s),
        ),
      const SizedBox(height: 8),
    ]),
  );
}
