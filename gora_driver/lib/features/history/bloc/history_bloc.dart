import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../services/driver_api_service.dart';
import '../ride_record.dart';

/// Which rides the list shows.
enum HistoryFilter { all, completed, cancelled }

abstract class HistoryEvent extends Equatable {
  @override List<Object?> get props => [];
}
/// (Re)loads the first page for the current filter.
class LoadHistoryEvent extends HistoryEvent {}
/// The next page of older rides (the history is served 50 at a time).
class LoadMoreHistoryEvent extends HistoryEvent {}
/// Shows All / Completed / Cancelled rides (first page again).
class SetHistoryFilterEvent extends HistoryEvent {
  final HistoryFilter filter;
  SetHistoryFilterEvent(this.filter);
  @override List<Object?> get props => [filter];
}

abstract class HistoryState extends Equatable {
  @override List<Object?> get props => [];
}
class HistoryInitial extends HistoryState {}
class HistoryLoading extends HistoryState {
  final HistoryFilter filter;
  HistoryLoading([this.filter = HistoryFilter.all]);
  @override List<Object?> get props => [filter];
}
class HistoryLoaded extends HistoryState {
  final List<RideRecord> trips;
  final HistoryFilter filter;
  // Set when the list below is empty because the request failed, not because
  // the driver genuinely has no rides — history_page.dart uses this to show
  // "couldn't load" instead of a misleading empty state.
  final bool loadFailed;
  /// The server has older rides than these.
  final bool hasMore;
  /// The next page is on its way.
  final bool loadingMore;
  /// Loading the next page failed; it can be retried.
  final bool moreFailed;
  HistoryLoaded(this.trips, {this.filter = HistoryFilter.all, this.loadFailed = false, this.hasMore = false, this.loadingMore = false, this.moreFailed = false});
  List<RideRecord> get rides => trips;
  @override List<Object?> get props => [trips.map((t) => t.id).join(','), filter, loadFailed, hasMore, loadingMore, moreFailed];
}

/// Whether [r] belongs under [f] (also applied on the app side, so an older
/// server that ignores `status=` still lists only the asked-for rides).
bool historyFilterMatches(HistoryFilter f, RideRecord r) => switch (f) {
      HistoryFilter.all => true,
      HistoryFilter.completed => r.isCompleted,
      HistoryFilter.cancelled => r.isCancelled,
    };

class HistoryBloc extends Bloc<HistoryEvent, HistoryState> {
  HistoryBloc() : super(HistoryInitial()) {
    on<LoadHistoryEvent>(_onLoad);
    on<LoadMoreHistoryEvent>(_onMore);
    on<SetHistoryFilterEvent>((e, emit) async {
      if (e.filter == _filter && state is HistoryLoaded && !(state as HistoryLoaded).loadFailed) return;
      _filter = e.filter;
      await _onLoad(LoadHistoryEvent(), emit);
    });
  }

  int _page = 0;
  HistoryFilter _filter = HistoryFilter.all;
  final List<RideRecord> _trips = [];

  Future<Map<String, dynamic>> _fetch(int page) {
    if (_filter == HistoryFilter.all) return DriverApiService.getTripHistory(page: page);
    final status = _filter == HistoryFilter.completed ? 'completed' : 'cancelled';
    return DriverApiService.get('/rides/driver/history?page=$page&limit=${DriverApiService.historyPageSize}&status=$status');
  }

  Future<void> _onLoad(LoadHistoryEvent e, Emitter emit) async {
    final f = _filter;
    emit(HistoryLoading(f));
    try {
      final res = await _fetch(1);
      if (res['error'] != null) throw Exception(res['error']);
      if (f != _filter) return; // the filter changed meanwhile
      _page = 1;
      _trips..clear()..addAll(_parse(res));
      emit(HistoryLoaded(List.of(_trips), filter: f, hasMore: res['hasMore'] == true));
    } catch (_) {
      // A real driver's ride list on a network error — showing realistic-looking
      // fake rides here would read as real ride history, not a loading failure.
      if (f == _filter) emit(HistoryLoaded(const [], filter: f, loadFailed: true));
    }
  }

  Future<void> _onMore(LoadMoreHistoryEvent e, Emitter emit) async {
    final cur = state;
    if (cur is! HistoryLoaded || !cur.hasMore || cur.loadingMore) return;
    final f = _filter;
    emit(HistoryLoaded(cur.trips, filter: f, hasMore: true, loadingMore: true));
    try {
      final res = await _fetch(_page + 1);
      if (res['error'] != null) throw Exception(res['error']);
      if (f != _filter) return;
      _page++;
      // A ride that moved up a page between the two calls is not shown twice.
      final seen = _trips.map((t) => t.id).toSet();
      _trips.addAll(_parse(res).where((t) => t.id.isEmpty || seen.add(t.id)));
      emit(HistoryLoaded(List.of(_trips), filter: f, hasMore: res['hasMore'] == true));
    } catch (_) {
      if (f == _filter) emit(HistoryLoaded(cur.trips, filter: f, hasMore: true, moreFailed: true));
    }
  }

  List<RideRecord> _parse(Map<String, dynamic> res) =>
      rideRecordsFrom(res['rides']).where((r) => historyFilterMatches(_filter, r)).toList();
}
