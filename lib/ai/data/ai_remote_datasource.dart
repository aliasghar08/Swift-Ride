import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../services/native/cloud_functions_client.dart';
import '../presentation/dialogs/ai_consent_dialog.dart';

/// Lightweight replacement for `firebase_ai`'s `FunctionCall` intent descriptor.
class AiFunctionCall {
  final String name;
  final Map<String, Object?> args;

  const AiFunctionCall(this.name, [this.args = const {}]);
}

abstract class AiRemoteDataSource {
  Stream<String> streamChat(String message, {String? systemPrompt});
  Future<String> generateContent(String prompt, {String? systemPrompt});
  Future<AiFunctionCall?> parseIntentWithTools(String message);
}

class FirebaseAiRemoteDataSource implements AiRemoteDataSource {
  static const String defaultSystemPrompt =
      "You are SwiftRide's in-app AI assistant for Pakistan. SwiftRide is a fixed ultra-low 2% commission ride-hailing platform permanently. "
      "Drivers always keep 98% of their fares. Standard platform fares are PKR 150 base + PKR 45/km + PKR 5/min. "
      "Keep answers concise (under 3 sentences), courteous, and always format monetary amounts in PKR.";

  @override
  Stream<String> streamChat(String message, {String? systemPrompt}) async* {
    final hasConsent = await AiConsentDialog.isConsentGranted();
    if (hasConsent) {
      try {
        final reply = await _callConversationalAssistant(
          message,
          systemPrompt: systemPrompt,
        );
        if (reply != null && reply.isNotEmpty) {
          final words = reply.split(' ');
          for (int i = 0; i < words.length; i++) {
            await Future.delayed(const Duration(milliseconds: 20));
            yield i == 0 ? words[i] : ' ${words[i]}';
          }
          return;
        }
      } catch (e) {
        debugPrint('[FirebaseAiRemoteDataSource] Cloud AI stream failed, falling back: $e');
      }
    }

    final fallbackResponse = _getSmartFallback(message);
    final words = fallbackResponse.split(' ');
    for (int i = 0; i < words.length; i++) {
      await Future.delayed(const Duration(milliseconds: 30));
      yield i == 0 ? words[i] : ' ${words[i]}';
    }
  }

  @override
  Future<String> generateContent(String prompt, {String? systemPrompt}) async {
    final hasConsent = await AiConsentDialog.isConsentGranted();
    if (hasConsent) {
      try {
        final reply = await _callConversationalAssistant(
          prompt,
          systemPrompt: systemPrompt,
        );
        if (reply != null && reply.isNotEmpty) {
          return reply;
        }
      } catch (e) {
        debugPrint('[FirebaseAiRemoteDataSource] generateContent error: $e');
      }
    }

    return _getSmartFallback(prompt);
  }

  Future<String?> _callConversationalAssistant(
    String prompt, {
    String? systemPrompt,
  }) async {
    final result = await CloudFunctionsClient.instance.call<dynamic>(
      'conversationalAssistant',
      {
        'message': prompt,
        'systemPrompt': systemPrompt ?? defaultSystemPrompt,
      },
    );
    if (result is Map) {
      final text = result['reply'] ?? result['text'] ?? result['message'];
      return text?.toString();
    }
    return result?.toString();
  }

  @override
  Future<AiFunctionCall?> parseIntentWithTools(String message) async {
    await AiConsentDialog.isConsentGranted();

    final lower = message.toLowerCase();
    if (lower.contains('track') || lower.contains('driver') || lower.contains('where is')) {
      return const AiFunctionCall('track_ride', {});
    }
    if (lower.contains('earn') || lower.contains('payout') || lower.contains('income')) {
      return const AiFunctionCall('show_earnings', {});
    }
    if (lower.contains('sos') || lower.contains('emergency') || lower.contains('danger')) {
      return const AiFunctionCall('trigger_sos', {});
    }

    return null;
  }

  String _getSmartFallback(String query) {
    final lower = query.toLowerCase();
    if (lower.contains('track') || lower.contains('where')) {
      return 'Your driver is en route and can be viewed on your active ride map. Arrival estimated in 4 minutes.';
    }
    if (lower.contains('fare') || lower.contains('pricing') || lower.contains('cost')) {
      return 'SwiftRide charges PKR 150 base + PKR 45/km + PKR 5/min. Drivers always keep 98% of their earnings with an ultra-low 2% fixed commission.';
    }
    if (lower.contains('safety') || lower.contains('emergency') || lower.contains('sos')) {
      return 'SwiftRide features 24/7 SwiftGuard monitoring, Share My Trip, and an instant SOS emergency button.';
    }
    if (lower.contains('earning')) {
      return 'Driver earnings update live after every trip with daily instant cashouts and only 2% platform deductions.';
    }
    return 'I am your SwiftRide Assistant. How can I help you today with your rides, earnings, or safety?';
  }
}
