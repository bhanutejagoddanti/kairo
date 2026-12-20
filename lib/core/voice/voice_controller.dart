import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/native_bridge.dart';

enum VoiceState { idle, listening, error }

/// Push-to-talk speech capture + spoken replies using Android system services.
///
/// Pipeline: speech → [SpeechRecognizer] text → AssistantEngine (Gemini) →
/// task engine → SQLite → reply spoken with system TTS.
/// `locale` is passed straight to the platform, so other languages only need
/// a setting, not code changes.
class VoiceController extends ChangeNotifier {
  VoiceController(this.native) {
    _sub = native.speechEvents.listen(_onEvent);
  }
  final NativeBridge native;
  late final StreamSubscription<SpeechEvent> _sub;

  VoiceState state = VoiceState.idle;
  String partial = '';
  String? error;
  double level = 0;
  String locale = '';
  Completer<String?>? _pending;

  bool get listening => state == VoiceState.listening;

  /// Starts listening; completes with the final transcript (or null).
  Future<String?> listen() async {
    error = null;
    if (!await native.requestMicPermission()) {
      error = 'Microphone permission is needed for voice input. You can still type.';
      state = VoiceState.error;
      notifyListeners();
      return null;
    }
    if (!await native.speechAvailable()) {
      error = 'Speech recognition is not available on this device. Please type instead.';
      state = VoiceState.error;
      notifyListeners();
      return null;
    }
    await native.stopSpeaking();
    _pending?.complete(null);
    _pending = Completer<String?>();
    partial = '';
    state = VoiceState.listening;
    notifyListeners();
    await native.startListening(locale: locale);
    return _pending!.future.timeout(const Duration(seconds: 30), onTimeout: () {
      native.cancelListening();
      _finish(null);
      return null;
    });
  }

  Future<void> stop() => native.stopListening();

  Future<void> cancel() async {
    await native.cancelListening();
    _finish(null);
  }

  void _finish(String? text) {
    state = VoiceState.idle;
    level = 0;
    final p = _pending;
    _pending = null;
    if (p != null && !p.isCompleted) p.complete(text);
    notifyListeners();
  }

  void _onEvent(SpeechEvent e) {
    switch (e.kind) {
      case 'partial':
        partial = e.text;
        notifyListeners();
      case 'level':
        level = ((e.level + 2) / 12).clamp(0.0, 1.0);
        notifyListeners();
      case 'final':
        partial = e.text;
        _finish(e.text.trim().isEmpty ? null : e.text.trim());
      case 'error':
        // "No match" after partial text: use what we heard.
        if (partial.trim().isNotEmpty && _pending != null) {
          _finish(partial.trim());
          return;
        }
        error = e.text;
        _finish(null);
        state = VoiceState.error;
        notifyListeners();
      case 'end':
        break;
    }
  }

  Future<void> speak(String text) => native.speak(_speakable(text), locale: locale);
  Future<void> stopSpeaking() => native.stopSpeaking();

  /// Strips symbols TTS would read out literally.
  static String _speakable(String s) => s.replaceAll(RegExp(r'[*_#`•⚠]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}
