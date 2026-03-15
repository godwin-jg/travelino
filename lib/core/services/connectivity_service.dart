import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

class ConnectivityService {
  Future<bool> isOnline() async {
    try {
      final socket = await Socket.connect(
        'google.com',
        443,
        timeout: const Duration(seconds: 5),
      );
      socket.destroy();
      return true;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Stream<bool> onConnectivityChange() {
    return Stream.periodic(const Duration(seconds: 10))
        .asyncMap((_) => isOnline())
        .distinct();
  }
}

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityService();
});

final connectivityProvider = StreamProvider<bool>((ref) async* {
  final service = ref.watch(connectivityServiceProvider);
  yield await service.isOnline();
  yield* service.onConnectivityChange();
});
