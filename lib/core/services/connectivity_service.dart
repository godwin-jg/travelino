import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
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

class ConnectivityService with WidgetsBindingObserver {
  ConnectivityService() {
    WidgetsBinding.instance.addObserver(this);
    _pollTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _probeConnectivity(),
    );
    _probeConnectivity();
    _resumeProbeTimer = Timer(
      const Duration(seconds: 2),
      () => _probeConnectivity(),
    );
  }

  final _controller = StreamController<bool>.broadcast();
  Timer? _pollTimer;
  Timer? _resumeProbeTimer;
  bool _isOnline = true;
  int _consecutiveFailures = 0;

  // Require 2 consecutive failures before declaring offline to avoid
  // transient wake-up network hiccups after screen-off/app-resume.
  static const _offlineFailureThreshold = 2;

  Stream<bool> get statusStream => _controller.stream;

  Future<void> _probeConnectivity() async {
    final online = await _checkOnline();
    if (online) {
      _consecutiveFailures = 0;
      _setOnline(true);
      return;
    }

    _consecutiveFailures += 1;
    if (_consecutiveFailures >= _offlineFailureThreshold) {
      _setOnline(false);
    }
  }

  void _setOnline(bool value) {
    if (_isOnline == value) return;
    _isOnline = value;
    if (!_controller.isClosed) {
      _controller.add(value);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _probeConnectivity();
      _resumeProbeTimer?.cancel();
      _resumeProbeTimer = Timer(
        const Duration(seconds: 2),
        () => _probeConnectivity(),
      );
    }
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _resumeProbeTimer?.cancel();
    _controller.close();
  }
}

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  final service = ConnectivityService();
  ref.onDispose(service.dispose);
  return service;
});

final connectivityProvider = StreamProvider<bool>((ref) {
  final service = ref.watch(connectivityServiceProvider);
  return service.statusStream;
});
