import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../services/driver_api_service.dart';
import '../../../models/models.dart';
import '../../../l10n/l10n.dart';

abstract class NotifEvent extends Equatable {
  @override List<Object?> get props => [];
}
class LoadNotifEvent extends NotifEvent {}

abstract class NotifState extends Equatable {
  @override List<Object?> get props => [];
}
class NotifInitial extends NotifState {}
class NotifLoading extends NotifState {}
class NotifLoaded extends NotifState {
  final List<NotificationModel> items;
  NotifLoaded(this.items);
  @override List<Object?> get props => [items];
}

/// Fix 9: the list could not be loaded — said so, with Retry (it used to
/// look like "No notifications").
class NotifError extends NotifState {}

class NotifBloc extends Bloc<NotifEvent, NotifState> {
  NotifBloc() : super(NotifInitial()) {
    on<LoadNotifEvent>(_onLoad);
  }
  Future<void> _onLoad(LoadNotifEvent e, Emitter emit) async {
    emit(NotifLoading());
    try {
      final res = await DriverApiService.getNotifications();
      if (res['error'] != null || res['_status'] != null) {
        emit(NotifError());
        return;
      }
      final raw = (res['notifications'] as List?) ?? const [];
      emit(NotifLoaded(raw.map((e) {
        final m = Map<String, dynamic>.from(e as Map);
        return NotificationModel(
          id: (m['id'] ?? '').toString(),
          title: (m['title'] ?? '').toString(),
          body: (m['body'] ?? '').toString(),
          time: _ago(m['sentAt']),
          type: (m['type'] ?? 'broadcast').toString(),
          imageUrl: (m['imageUrl'] ?? '').toString(),
          source: (m['source'] ?? '').toString(),
          rideId: (m['rideId'] ?? '').toString(),
          // The backend does not track per-driver read state yet, so nothing
          // is claimed to be read rather than inventing a flag.
          isRead: false,
        );
      }).toList()));
    } catch (_) {
      emit(NotifError());
    }
  }

  static String _ago(dynamic iso) {
    final t = DateTime.tryParse((iso ?? '').toString())?.toLocal();
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now'.tr;
    if (d.inMinutes < 60) return '{n}m ago'.trf({'n': d.inMinutes});
    if (d.inHours < 24) return '{n}h ago'.trf({'n': d.inHours});
    if (d.inDays < 7) return '{n}d ago'.trf({'n': d.inDays});
    return '${t.day}/${t.month}/${t.year}';
  }
}
