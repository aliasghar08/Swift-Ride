import 'dart:async';
import 'package:flutter/material.dart';
import '../../../domain/models/cargo_details_model.dart';
import '../../../services/native/native_audio_service.dart';
import '../../data/ai_repository.dart';
import '../../domain/ai_message.dart';

class CargoIntentExtraction {
  final double weightKg;
  final String category;
  final ParcelSizePreset sizePreset;
  final DeliverySpeedMode speedMode;
  final bool isFragile;
  final String destination;

  const CargoIntentExtraction({
    required this.weightKg,
    required this.category,
    this.sizePreset = ParcelSizePreset.shoebox,
    this.speedMode = DeliverySpeedMode.directExpress,
    required this.isFragile,
    required this.destination,
  });
}

class AiChatProvider extends ChangeNotifier {
  final AiRepository _repository;
  final NativeAudioService _audioService;
  final List<AiMessage> _messages = [];
  bool _isGenerating = false;
  bool _isListening = false;
  String? _lastError;
  CargoIntentExtraction? _lastCargoIntent;

  CargoIntentExtraction? get lastCargoIntent => _lastCargoIntent;

  /// Parses natural-language cargo booking requests (e.g. "Send an 8 kg parcel to Superior College").
  static CargoIntentExtraction? parseCargoIntent(String text) {
    final lower = text.toLowerCase();
    final hasCargoKeyword = RegExp(
      r'\b(parcel|cargo|package|deliver|delivery|send|courier|box)\b',
    ).hasMatch(lower);
    if (!hasCargoKeyword) return null;

    final weightMatch = RegExp(r'(\d+(?:\.\d+)?)\s*(?:kg|kilo|kilograms?)\b')
        .firstMatch(lower);
    final rawWeight =
        weightMatch != null ? (double.tryParse(weightMatch.group(1)!) ?? 2.0) : 2.0;
    final clampedWeight = rawWeight.clamp(0.1, CargoDetails.maxWeightKg).toDouble();

    final isFragile = lower.contains('fragile') || lower.contains('glass');
    String category = 'Documents';
    if (isFragile) {
      category = 'Fragile';
    } else if (lower.contains('food') || lower.contains('grocer')) {
      category = 'Food/Groceries';
    } else if (lower.contains('electr') || lower.contains('laptop') || lower.contains('phone')) {
      category = 'Electronics';
    } else if (lower.contains('cloth') || lower.contains('box') || lower.contains('carton')) {
      category = 'Clothing/Box';
    }

    ParcelSizePreset sizePreset = ParcelSizePreset.shoebox;
    if (lower.contains('flyer') || lower.contains('envelope') || lower.contains('document')) {
      sizePreset = ParcelSizePreset.flyer;
    } else if (lower.contains('trunk') || lower.contains('appliance') || lower.contains('luggage')) {
      sizePreset = ParcelSizePreset.trunkBox;
    } else if (lower.contains('carton') || clampedWeight > 5.0) {
      sizePreset = ParcelSizePreset.mediumCarton;
    }

    final wantsBatch = lower.contains('batch') || lower.contains('saver');
    final speedMode = (wantsBatch &&
            clampedWeight <= CargoDetails.maxBatchWeightKg &&
            !isFragile &&
            sizePreset.isBatchSizeEligible)
        ? DeliverySpeedMode.routeSaverBatch
        : DeliverySpeedMode.directExpress;

    final destMatch = RegExp(r'\bto\s+([A-Za-z0-9 ,.-]{2,60})', caseSensitive: false)
        .firstMatch(text.trim());
    final destination = destMatch?.group(1)?.trim() ?? '';

    return CargoIntentExtraction(
      weightKg: clampedWeight,
      category: category,
      sizePreset: sizePreset,
      speedMode: speedMode,
      isFragile: isFragile,
      destination: destination,
    );
  }

  AiChatProvider({AiRepository? repository, NativeAudioService? audioService})
      : _repository = repository ?? AiRepository(),
        _audioService = audioService ?? NativeAudioService() {
    // Initial welcome message
    _messages.add(
      AiMessage.model(
        'Hello! I am your SwiftRide Assistant. How can I assist you with your rides, earnings, or safety today?',
      ),
    );
  }

  List<AiMessage> get messages => List.unmodifiable(_messages);
  bool get isGenerating => _isGenerating;
  bool get isListening => _isListening;
  String? get lastError => _lastError;

  List<String> getSuggestedPrompts(String role) {
    if (role == 'driver') {
      return [
        'How can I maximize earnings today?',
        'Where are current high-demand zones?',
        'Show my vehicle maintenance status',
        'Explain permanent 2% commission policy',
      ];
    }
    return [
      'Where is my driver right now?',
      'How are SwiftRide fares calculated?',
      'What safety features are active?',
      'I need to trigger emergency SOS',
    ];
  }

  Future<void> sendMessage(
    String text, {
    String role = 'rider',
    Function(String intent)? onIntentDetected,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _isGenerating) return;

    _lastError = null;
    final userMsg = AiMessage.user(trimmed);
    _messages.add(userMsg);
    notifyListeners();

    // 0. Check for Swift Cargo natural-language booking intent
    final cargoIntent = parseCargoIntent(trimmed);
    if (cargoIntent != null) {
      _lastCargoIntent = cargoIntent;
      _messages[_messages.length - 1] = userMsg.copyWith(intent: 'book_cargo');
      onIntentDetected?.call('book_cargo');
      final destText = cargoIntent.destination.isNotEmpty
          ? ' to ${cargoIntent.destination}'
          : '';
      _messages.add(
        AiMessage.model(
          'Preparing Swift Cargo (${cargoIntent.weightKg.toStringAsFixed(1)} kg • ${cargoIntent.category})$destText. Opening cargo booking details...',
          intent: 'book_cargo',
        ),
      );
      notifyListeners();
      return;
    }

    // 1. Check for action intent via tool declarations
    try {
      final functionCall = await _repository.parseUserIntent(trimmed);
      if (functionCall != null) {
        final intentName = functionCall.name;
        _messages[_messages.length - 1] = userMsg.copyWith(intent: intentName);

        if (onIntentDetected != null) {
          onIntentDetected(intentName);
        }

        // Add feedback message for recognized intent
        String actionFeedback;
        switch (intentName) {
          case 'track_ride':
            actionFeedback = 'Opening active ride tracker on your live map...';
            break;
          case 'show_earnings':
            actionFeedback = 'Loading your real-time driver earnings dashboard...';
            break;
          case 'trigger_sos':
            actionFeedback = 'ALERT: Initiating SwiftRide emergency SOS protocol...';
            break;
          default:
            actionFeedback = 'Action recognized: $intentName';
        }

        _messages.add(AiMessage.model(actionFeedback, intent: intentName));
        notifyListeners();
        return;
      }
    } catch (e) {
      debugPrint('[AiChatProvider] Intent parsing notice: $e');
    }

    // 2. Stream AI response with Gemini 3.8 Flash
    _isGenerating = true;
    final modelMsg = AiMessage.model('', isStreaming: true);
    _messages.add(modelMsg);
    notifyListeners();

    final buffer = StringBuffer();
    try {
      await for (final chunk in _repository.streamChat(trimmed, role: role)) {
        buffer.write(chunk);
        final lastIdx = _messages.length - 1;
        _messages[lastIdx] = _messages[lastIdx].copyWith(
          content: buffer.toString(),
          isStreaming: true,
        );
        notifyListeners();
      }
    } catch (e) {
      _lastError = e.toString();
      buffer.write(' I apologize, I encountered a temporary connection issue. Please try again.');
    } finally {
      final lastIdx = _messages.length - 1;
      _messages[lastIdx] = _messages[lastIdx].copyWith(
        content: buffer.toString().trim(),
        isStreaming: false,
      );
      _isGenerating = false;
      notifyListeners();
    }
  }

  Future<void> toggleVoiceListening({Function(String text)? onTranscribed}) async {
    if (_isListening) {
      _isListening = false;
      notifyListeners();
      await _audioService.stopListeningForSpeech();
      return;
    }

    _isListening = true;
    notifyListeners();

    final nativeTranscript = await _audioService.listenForSpeech();
    if (!_isListening) return;

    if (nativeTranscript != null && nativeTranscript.isNotEmpty) {
      _isListening = false;
      notifyListeners();
      if (onTranscribed != null) {
        onTranscribed(nativeTranscript);
      }
      return;
    }

    // Fallback when running in environments without hardware microphone / speech engine
    await Future.delayed(const Duration(milliseconds: 1200));
    if (_isListening) {
      _isListening = false;
      const fallbackText = 'Where is my active driver right now?';
      notifyListeners();
      if (onTranscribed != null) {
        onTranscribed(fallbackText);
      }
    }
  }

  void clearConversation() {
    _messages.clear();
    _messages.add(
      AiMessage.model('Conversation reset. How can I assist you today?'),
    );
    notifyListeners();
  }
}
