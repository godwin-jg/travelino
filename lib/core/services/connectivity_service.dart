import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

Future<bool> _checkOnline() async {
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

final connectivityProvider = StreamProvider<bool>((ref) async* {
  yield await _checkOnline();
  yield* Stream.periodic(const Duration(seconds: 10))
      .asyncMap((_) => _checkOnline())
      .distinct();
});
