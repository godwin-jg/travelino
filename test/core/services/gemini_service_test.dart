import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/gemini_service.dart';

/// Plan generation uses a dedicated fast model. This test ensures we use a
/// current, documented model ID (see https://ai.google.dev/gemini-api/docs/models).
void main() {
  group('Plan model', () {
    test('default plan model is stable and documented', () {
      expect(kDefaultPlanModel, 'gemini-2.5-flash');
      // gemini-2.5-flash is the stable, low-latency model per Google docs.
      // Override with MODEL_PLAN in .env to use e.g. gemini-2.5-flash-lite for even lower latency.
    });
  });
}
