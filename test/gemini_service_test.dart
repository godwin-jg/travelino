import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:travelino/core/services/gemini_service.dart';

void main() {
  test('Test Gemini Service models', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await dotenv.load(fileName: ".env");
    final service = GeminiService.fromEnv();
    
    print('--- GEMINI SERVICE CONFIGURATION ---');
    print('Expert Model: ${service.expert.model}');
    print('Workhorse Model: ${service.workhorse.model}');
    print('Budget Model: ${service.budget.model}');
    print('Primary Plan Model: ${service.planModelId}');
    print('Backup Plan Model: ${service.planBackupModelId}');
    print('------------------------------------');
  });
}
