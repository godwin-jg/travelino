import 'package:flutter/material.dart';

extension AppToastExtension on BuildContext {
  void showSuccessToast(String message) {
    ScaffoldMessenger.of(this).clearSnackBars();
    final mediaQuery = MediaQuery.of(this);
    final topPadding = mediaQuery.padding.top;
    final screenHeight = mediaQuery.size.height;

    ScaffoldMessenger.of(this).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF137333), // Google Material Green
        margin: EdgeInsets.only(
          top: topPadding + 12,
          bottom: screenHeight - topPadding - 80,
          left: 16,
          right: 16,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Row(
          children: [
            const Icon(Icons.check_circle_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void showErrorToast(String message) {
    ScaffoldMessenger.of(this).clearSnackBars();
    final mediaQuery = MediaQuery.of(this);
    final topPadding = mediaQuery.padding.top;
    final screenHeight = mediaQuery.size.height;

    ScaffoldMessenger.of(this).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFFC5221F), // Google Material Red
        margin: EdgeInsets.only(
          top: topPadding + 12,
          bottom: screenHeight - topPadding - 80,
          left: 16,
          right: 16,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Row(
          children: [
            const Icon(Icons.error_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  void showInfoToast(String message) {
    ScaffoldMessenger.of(this).clearSnackBars();
    final mediaQuery = MediaQuery.of(this);
    final topPadding = mediaQuery.padding.top;
    final screenHeight = mediaQuery.size.height;

    ScaffoldMessenger.of(this).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF1A73E8), // Google Material Blue
        margin: EdgeInsets.only(
          top: topPadding + 12,
          bottom: screenHeight - topPadding - 80,
          left: 16,
          right: 16,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Row(
          children: [
            const Icon(Icons.info_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }
}
