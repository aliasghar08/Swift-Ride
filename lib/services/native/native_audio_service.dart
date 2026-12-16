import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'native_channel_constants.dart';

enum VoicePromptPriority { normal, high }

class VoicePrompt {
  final String text;
  final String? fallbackText;
  final String locale;
  final VoicePromptPriority priority;
  final DateTime enqueuedAt;

  VoicePrompt({
    required this.text,
    this.fallbackText,
    this.locale = 'en-US',
    this.priority = VoicePromptPriority.normal,
    DateTime? enqueuedAt,
  }) : enqueuedAt = enqueuedAt ?? DateTime.now();
}

/// Bounded preemptive priority queue (capacity 4) for turn-by-turn voice prompts.
/// - High-priority prompts (imminent turn <= 40m or off-route) preempt queued
///   normal prompts and interrupt active normal-priority speech.
/// - Drops stale prompts older than 8 seconds.
/// - Supports `ur-PK` with automatic fallback to `en-US` if `speak` returns false.
class NavigationVoiceQueue {
  static const int maxCapacity = 4;
  static const Duration maxStaleAge = Duration(seconds: 8);

  final Future<bool> Function(String text, String locale) _speaker;
  final Future<bool> Function() _stopper;
  final DateTime Function() _now;

  final List<VoicePrompt> _queue = <VoicePrompt>[];
  bool _isDraining = false;
  VoicePromptPriority? _activePriority;

  NavigationVoiceQueue({
    required Future<bool> Function(String text, String locale) speaker,
    required Future<bool> Function() stopper,
    DateTime Function()? now,
  })  : _speaker = speaker,
        _stopper = stopper,
        _now = now ?? DateTime.now;

  @visibleForTesting
  int get pendingCount => _queue.length;

  Future<void> enqueue(VoicePrompt prompt) async {
    final cutoff = _now().subtract(maxStaleAge);
    _queue.removeWhere((p) => p.enqueuedAt.isBefore(cutoff));

    if (prompt.priority == VoicePromptPriority.high) {
      _queue.removeWhere((p) => p.priority == VoicePromptPriority.normal);
      if (_isDraining && _activePriority == VoicePromptPriority.normal) {
        await _stopper();
      }
      _queue.insert(0, prompt);
    } else {
      _queue.add(prompt);
    }

    while (_queue.length > maxCapacity) {
      final normalIdx =
          _queue.lastIndexWhere((p) => p.priority == VoicePromptPriority.normal);
      if (normalIdx != -1) {
        _queue.removeAt(normalIdx);
      } else {
        _queue.removeLast();
      }
    }

    if (!_isDraining) {
      await _drain();
    }
  }

  Future<void> _drain() async {
    _isDraining = true;
    try {
      while (_queue.isNotEmpty) {
        final next = _queue.removeAt(0);
        if (_now().difference(next.enqueuedAt) > maxStaleAge) {
          continue;
        }
        _activePriority = next.priority;
        final ok = await _speaker(next.text, next.locale);
        if (!ok && next.locale != 'en-US') {
          await _speaker(next.fallbackText ?? next.text, 'en-US');
        }
      }
    } finally {
      _activePriority = null;
      _isDraining = false;
    }
  }

  void clear() {
    _queue.clear();
  }
}

/// Zero-dependency audio and speech service interfacing with native Android
/// ToneGenerator/TextToSpeech and iOS AVSpeechSynthesizer/AudioServices.
/// Replaces external dependencies like audioplayers and flutter_tts.
class NativeAudioService {
  static const MethodChannel _channel = MethodChannel(NativeChannelConstants.audioChannel);

  late final NavigationVoiceQueue _voiceQueue = NavigationVoiceQueue(
    speaker: (text, locale) => speak(text, locale: locale),
    stopper: stop,
  );

  /// Enqueues a turn-by-turn or off-route voice prompt through the preemptive
  /// priority queue (with automatic `ur-PK` -> `en-US` fallback).
  Future<void> enqueueVoicePrompt({
    required String text,
    String? fallbackText,
    String locale = 'en-US',
    VoicePromptPriority priority = VoicePromptPriority.normal,
  }) {
    return _voiceQueue.enqueue(
      VoicePrompt(
        text: text,
        fallbackText: fallbackText,
        locale: locale,
        priority: priority,
      ),
    );
  }

  /// Speaks [text] aloud using native device Text-to-Speech engine.
  Future<bool> speak(String text, {String locale = 'en-US'}) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        NativeChannelConstants.methodSpeakText,
        {'text': text, 'locale': locale},
      );
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Plays a native audio tone or warning siren.
  /// [toneType] can be 'alert', 'siren', 'beep', or 'success'.
  Future<bool> playAlertTone([String toneType = 'alert']) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        NativeChannelConstants.methodPlayAlertTone,
        {'type': toneType},
      );
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Immediately stops any ongoing speech synthesis or audio tone.
  Future<bool> stop() async {
    try {
      final res = await _channel.invokeMethod<bool>(
        NativeChannelConstants.methodStopAudio,
      );
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Starts native speech-to-text recognition using iOS SFSpeechRecognizer /
  /// Android SpeechRecognizer and returns the transcribed string if available.
  Future<String?> listenForSpeech() async {
    try {
      final transcript = await _channel.invokeMethod<String>(
        NativeChannelConstants.methodStartSpeechListening,
      );
      final trimmed = transcript?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } catch (_) {
      return null;
    }
  }

  /// Stops active speech-to-text recognition session.
  Future<void> stopListeningForSpeech() async {
    try {
      await _channel.invokeMethod<void>(
        NativeChannelConstants.methodStopSpeechListening,
      );
    } catch (_) {}
  }
}
