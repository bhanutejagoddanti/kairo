import 'dart:async';

import 'package:flutter/services.dart';

/// Single method channel to the Kotlin host (MainActivity.kt).
///
/// Replaces four plugins (speech_to_text, flutter_tts,
/// flutter_local_notifications, flutter_secure_storage) with ~400 lines of
/// Kotlin that call Android system services directly.
class NativeBridge {
  NativeBridge._() {
    _ch.setMethodCallHandler(_onCall);
  }
  static final NativeBridge instance = NativeBridge._();
  static const _ch = MethodChannel('kairo/native');

  final _speech = StreamController<SpeechEvent>.broadcast();
  final _ttsDone = StreamController<void>.broadcast();
  final _taps = StreamController<String>.broadcast();
  final _mic = StreamController<MicChunk>.broadcast();
  final _speaking = StreamController<bool>.broadcast();
  final _voiceErr = StreamController<String>.broadcast();

  /// 100 ms chunks of 16 kHz mono PCM16 while a live voice session runs.
  Stream<MicChunk> get micChunks => _mic.stream;

  /// true while Gemini's voice is audible on the speaker.
  Stream<bool> get speaking => _speaking.stream;
  Stream<String> get voiceErrors => _voiceErr.stream;

  Stream<SpeechEvent> get speechEvents => _speech.stream;
  Stream<void> get ttsDone => _ttsDone.stream;

  /// Task ids from notification taps.
  Stream<String> get notificationTaps => _taps.stream;

  Future<dynamic> _onCall(MethodCall c) async {
    final a = (c.arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (c.method) {
      case 'speech.partial':
        _speech.add(SpeechEvent.partial(a['text'] as String? ?? ''));
      case 'speech.final':
        _speech.add(SpeechEvent.finalText(a['text'] as String? ?? ''));
      case 'speech.level':
        _speech.add(SpeechEvent.level((a['rms'] as num?)?.toDouble() ?? 0));
      case 'speech.error':
        _speech.add(SpeechEvent.error(a['code'] as int? ?? -1, a['message'] as String? ?? 'Speech error'));
      case 'speech.end':
        _speech.add(const SpeechEvent.end());
      case 'voice.mic':
        final pcm = a['pcm'];
        if (pcm is Uint8List) _mic.add(MicChunk(pcm, (a['level'] as num?)?.toDouble() ?? 0));
      case 'voice.speaking':
        _speaking.add(a['on'] == true);
      case 'voice.error':
        _voiceErr.add(a['message'] as String? ?? 'Audio error');
      case 'tts.done':
        _ttsDone.add(null);
      case 'notification.tap':
        final id = a['taskId'] as String?;
        if (id != null) _taps.add(id);
    }
  }

  Future<T?> _invoke<T>(String m, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<T>(m, args);
    } on MissingPluginException {
      return null; // tests / non-Android
    }
  }

  // ---- speech recognition (android.speech.SpeechRecognizer)
  Future<bool> speechAvailable() async => await _invoke<bool>('speech.available') ?? false;
  Future<bool> requestMicPermission() async => await _invoke<bool>('perm.mic') ?? false;
  Future<void> startListening({String locale = ''}) => _invoke('speech.start', {'locale': locale});
  Future<void> stopListening() => _invoke('speech.stop');
  Future<void> cancelListening() => _invoke('speech.cancel');

  // ---- live voice: full-duplex PCM (AudioRecord + AudioTrack)
  /// Starts mic capture + speaker. Returns null if unavailable, else whether
  /// the device has a hardware echo canceller.
  Future<({bool ok, bool echoCancel})> voiceStart() async {
    final r = (await _invoke<Map<Object?, Object?>>('voice.start'))?.cast<String, Object?>();
    return (ok: r?['ok'] == true, echoCancel: r?['echoCancel'] == true);
  }

  Future<void> voicePlay(Uint8List pcm) => _invoke('voice.play', {'pcm': pcm});
  Future<void> voiceFlush() => _invoke('voice.flush');
  Future<void> voiceMute(bool muted) => _invoke('voice.mute', {'muted': muted});
  Future<void> voiceStop() => _invoke('voice.stop');

  // ---- text-to-speech (android.speech.tts.TextToSpeech)
  Future<void> speak(String text, {String locale = ''}) => _invoke('tts.speak', {'text': text, 'locale': locale});
  Future<void> stopSpeaking() => _invoke('tts.stop');

  // ---- notifications (AlarmManager + NotificationManager)
  Future<bool> requestNotificationPermission() async => await _invoke<bool>('perm.notify') ?? false;
  Future<bool> notificationsEnabled() async => await _invoke<bool>('notify.enabled') ?? false;
  Future<bool> canScheduleExact() async => await _invoke<bool>('notify.canExact') ?? false;
  Future<void> openExactAlarmSettings() => _invoke('notify.exactSettings');
  Future<void> scheduleNotification({
    required int id,
    required DateTime at,
    required String title,
    required String body,
    String? taskId,
  }) =>
      _invoke('notify.schedule', {
        'id': id,
        'at': at.toUtc().millisecondsSinceEpoch,
        'title': title,
        'body': body,
        'taskId': taskId,
      });
  Future<void> cancelNotification(int id) => _invoke('notify.cancel', {'id': id});
  Future<String?> launchTaskId() => _invoke<String>('notify.launchTask');

  // ---- secure storage (AES-GCM key in AndroidKeyStore)
  Future<void> secureWrite(String key, String value) => _invoke('secure.write', {'key': key, 'value': value});
  Future<String?> secureRead(String key) => _invoke<String>('secure.read', {'key': key});
  Future<void> secureDelete(String key) => _invoke('secure.delete', {'key': key});
}

class MicChunk {
  final Uint8List pcm;
  final double level; // RMS 0..1
  const MicChunk(this.pcm, this.level);
}

class SpeechEvent {
  final String kind; // partial | final | level | error | end
  final String text;
  final double level;
  final int code;
  const SpeechEvent._(this.kind, {this.text = '', this.level = 0, this.code = 0});
  const SpeechEvent.partial(String t) : this._('partial', text: t);
  const SpeechEvent.finalText(String t) : this._('final', text: t);
  const SpeechEvent.level(double l) : this._('level', level: l);
  const SpeechEvent.error(int c, String m) : this._('error', code: c, text: m);
  const SpeechEvent.end() : this._('end');
}
