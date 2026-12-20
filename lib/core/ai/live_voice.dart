import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/native_bridge.dart';
import 'gemini_client.dart';

/// Audio I/O used by [LiveVoiceSession]. On Android it is [NativeVoiceAudio]
/// (AudioRecord + AudioTrack); tests feed recorded PCM instead.
abstract class VoiceAudio {
  Stream<MicChunk> get mic;
  Stream<bool> get speaking;
  Stream<String> get errors;
  Future<({bool ok, bool echoCancel})> start();
  Future<void> play(Uint8List pcm24k);
  Future<void> flush();
  Future<void> mute(bool muted);
  Future<void> stop();
}

class NativeVoiceAudio implements VoiceAudio {
  NativeVoiceAudio(this.native);
  final NativeBridge native;
  @override
  Stream<MicChunk> get mic => native.micChunks;
  @override
  Stream<bool> get speaking => native.speaking;
  @override
  Stream<String> get errors => native.voiceErrors;
  @override
  Future<({bool ok, bool echoCancel})> start() => native.voiceStart();
  @override
  Future<void> play(Uint8List pcm24k) => native.voicePlay(pcm24k);
  @override
  Future<void> flush() => native.voiceFlush();
  @override
  Future<void> mute(bool muted) => native.voiceMute(muted);
  @override
  Future<void> stop() => native.voiceStop();
}

enum LiveStatus { connecting, listening, hearing, thinking, speaking, reconnecting, ended, error }

/// One completed exchange of the voice conversation.
class VoiceTurn {
  final String user;
  final String model;
  final int toolCalls;
  final bool interrupted;
  const VoiceTurn(this.user, this.model, this.toolCalls, {this.interrupted = false});
}

/// A continuous, full-duplex voice conversation with Gemini Live
/// (BidiGenerateContent over WebSocket):
///
///   mic 16 kHz PCM ──▶ realtimeInput ──▶ Gemini (server VAD decides when the
///   user finished; patient end-of-speech so pauses don't cut you off)
///   Gemini ──▶ 24 kHz native-audio voice ──▶ speaker, plus transcripts of both
///   sides, plus function calls executed by the app's [ToolExecutor].
///
/// Talking while Kairo speaks interrupts it (barge-in): playback is flushed
/// immediately. Sessions resume transparently when the server rotates the
/// connection (`goAway`), using the resumption handle.
class LiveVoiceSession extends ChangeNotifier {
  LiveVoiceSession({
    required this.audio,
    required this.apiKey,
    required this.model,
    required this.voiceName,
    required this.systemInstruction,
    required this.functionDeclarations,
    required this.onTool,
    required this.onTurn,
  });

  final VoiceAudio audio;
  final String apiKey;
  final String model;
  final String voiceName;
  final String systemInstruction;
  final List<Map<String, Object?>> functionDeclarations;
  final Future<Map<String, Object?>> Function(String name, Map<String, Object?> args) onTool;
  final Future<void> Function(VoiceTurn turn) onTurn;

  static const _url = 'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent';

  LiveStatus status = LiveStatus.connecting;
  String? error;
  String userText = '';
  String modelText = '';
  double level = 0;
  bool muted = false;
  bool echoCancel = false;
  final List<VoiceTurn> turns = [];

  WebSocket? _ws;
  StreamSubscription<Object?>? _wsSub;
  final List<StreamSubscription<Object?>> _subs = [];
  bool _ready = false;
  bool _closing = false;
  bool _speakingNow = false;
  DateTime _speakingEnded = DateTime.fromMillisecondsSinceEpoch(0);
  String? _resumeHandle;
  int _reconnects = 0;
  int _turnTools = 0;
  int _pendingTools = 0;
  DateTime _lastLevelNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _chain = Future<void>.value();
  bool _dropAudio = false;

  bool get active => status != LiveStatus.ended && status != LiveStatus.error;

  Future<void> start() async {
    _set(LiveStatus.connecting);
    final a = await audio.start();
    if (!a.ok) {
      _fail('Could not open the microphone.');
      return;
    }
    echoCancel = a.echoCancel;
    _subs
      ..add(audio.mic.listen(_onMic))
      ..add(audio.speaking.listen(_onSpeaking))
      ..add(audio.errors.listen((e) => _fail(e)));
    await _connect();
  }

  Future<void> _connect() async {
    _ready = false;
    try {
      _ws = await WebSocket.connect(_url, headers: {'x-goog-api-key': apiKey}).timeout(const Duration(seconds: 15));
    } on TimeoutException {
      return _fail(const GeminiError(-2, 'timeout').friendly);
    } on SocketException catch (e) {
      return _fail(GeminiError(-1, e.message).friendly);
    } on WebSocketException catch (e) {
      return _fail('Could not reach Gemini Live: ${e.message}');
    }
    final ws = _ws!;
    ws.add(jsonEncode({
      'setup': {
        'model': 'models/$model',
        'generationConfig': {
          'responseModalities': ['AUDIO'],
          'speechConfig': {
            'voiceConfig': {
              'prebuiltVoiceConfig': {'voiceName': voiceName}
            }
          },
        },
        'systemInstruction': {
          'parts': [
            {'text': systemInstruction}
          ]
        },
        'tools': [
          {'functionDeclarations': functionDeclarations}
        ],
        'inputAudioTranscription': <String, Object?>{},
        'outputAudioTranscription': <String, Object?>{},
        // Patient turn-taking: a short pause mid-sentence doesn't end the turn.
        'realtimeInputConfig': {
          'automaticActivityDetection': {
            'endOfSpeechSensitivity': 'END_SENSITIVITY_LOW',
            'silenceDurationMs': 900,
            'prefixPaddingMs': 200,
          }
        },
        'contextWindowCompression': {'slidingWindow': <String, Object?>{}},
        'sessionResumption': {if (_resumeHandle != null) 'handle': _resumeHandle},
      }
    }));
    // Messages are handled strictly in order so audio chunks never interleave.
    _wsSub = ws.listen((raw) => _chain = _chain.then((_) => _onMessage(raw)).catchError((Object e) => debugPrint('live message failed: $e')), onError: (Object e) => _onClosed('$e'), onDone: () => _onClosed(ws.closeReason ?? ''));
    // Setup must complete promptly.
    Future<void>.delayed(const Duration(seconds: 15), () {
      if (!_ready && identical(_ws, ws) && active) _fail('Gemini Live did not respond. Check your connection.');
    });
  }

  void _send(Map<String, Object?> m) {
    final ws = _ws;
    if (ws != null && ws.readyState == WebSocket.open) ws.add(jsonEncode(m));
  }

  // ------------------------------------------------------------------ audio

  static final Uint8List _silence = Uint8List(3200);

  void _onMic(MicChunk c) {
    level = (c.level * 6).clamp(0.0, 1.0);
    final now = DateTime.now();
    if (now.difference(_lastLevelNotify).inMilliseconds > 90) {
      _lastLevelNotify = now;
      notifyListeners();
    }
    if (!_ready) return;
    // Without a hardware echo canceller the mic would hear Kairo's own voice
    // and interrupt it; gate the mic while it speaks (plus a short tail).
    final echoGate = !echoCancel && (_speakingNow || now.difference(_speakingEnded).inMilliseconds < 300);
    final pcm = (muted || echoGate) ? (c.pcm.length == _silence.length ? _silence : Uint8List(c.pcm.length)) : c.pcm;
    _send({
      'realtimeInput': {
        'audio': {'data': base64Encode(pcm), 'mimeType': 'audio/pcm;rate=16000'}
      }
    });
  }

  void _onSpeaking(bool on) {
    _speakingNow = on;
    if (!on) _speakingEnded = DateTime.now();
    if (on) {
      _set(LiveStatus.speaking);
    } else if (status == LiveStatus.speaking) {
      _set(LiveStatus.listening);
    }
  }

  /// Stops Kairo talking now (tap on the orb); the rest of that reply is dropped.
  Future<void> interrupt() async {
    if (!_speakingNow && status != LiveStatus.speaking) return;
    _dropAudio = true;
    await audio.flush();
    _set(LiveStatus.listening);
  }

  Future<void> setMuted(bool m) async {
    muted = m;
    await audio.mute(m);
    notifyListeners();
  }

  // --------------------------------------------------------------- protocol

  Future<void> _onMessage(Object? raw) async {
    if (_closing) return;
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(raw is String ? raw : utf8.decode(raw as List<int>)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (m.containsKey('setupComplete')) {
      _ready = true;
      _reconnects = 0;
      _set(LiveStatus.listening);
      return;
    }
    final resume = m['sessionResumptionUpdate'] as Map<String, dynamic>?;
    if (resume != null && resume['resumable'] == true && resume['newHandle'] is String) {
      _resumeHandle = resume['newHandle'] as String;
    }
    final va = (m['voiceActivity'] as Map?)?['type'];
    if (va == 'ACTIVITY_START' && status != LiveStatus.speaking) _set(LiveStatus.hearing);
    if (va == 'ACTIVITY_END' && status == LiveStatus.hearing) _set(LiveStatus.thinking);

    final call = m['toolCall'] as Map<String, dynamic>?;
    if (call != null) await _handleTools(call);

    final sc = m['serverContent'] as Map<String, dynamic>?;
    if (sc != null) {
      final inT = (sc['inputTranscription'] as Map?)?['text'] as String?;
      if (inT != null && inT.isNotEmpty) {
        // User is talking over audio that is still playing locally: stop it.
        if (_speakingNow && inT.trim().isNotEmpty) await audio.flush();
        userText += inT;
        if (status == LiveStatus.listening) _set(LiveStatus.hearing);
        notifyListeners();
      }
      final outT = (sc['outputTranscription'] as Map?)?['text'] as String?;
      if (outT != null && outT.isNotEmpty) {
        modelText += outT;
        notifyListeners();
      }
      for (final p in ((sc['modelTurn'] as Map?)?['parts'] as List?) ?? const []) {
        final d = (p as Map)['inlineData'] as Map?;
        if (d != null && d['data'] is String && !_dropAudio) await audio.play(base64Decode(d['data'] as String));
      }
      if (sc['interrupted'] == true || sc['turnComplete'] == true) _dropAudio = false;
      if (sc['interrupted'] == true) {
        await audio.flush();
        await _finishTurn(interrupted: true);
        _set(LiveStatus.hearing);
      }
      if (sc['turnComplete'] == true && _pendingTools == 0 && modelText.trim().isNotEmpty) {
        await _finishTurn();
      }
    }
    if (m['goAway'] != null) await _reconnect();
  }

  Future<void> _handleTools(Map<String, dynamic> call) async {
    _set(LiveStatus.thinking);
    final fcs = ((call['functionCalls'] as List?) ?? const []).cast<Map<String, dynamic>>();
    _pendingTools += fcs.length;
    final responses = <Map<String, Object?>>[];
    for (final fc in fcs) {
      _turnTools++;
      final name = fc['name'] as String;
      final args = (fc['args'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
      Map<String, Object?> out;
      try {
        out = await onTool(name, args);
      } catch (e) {
        out = {'error': e.toString()};
      }
      responses.add({'id': fc['id'], 'name': name, 'response': out});
    }
    _pendingTools -= fcs.length;
    _send({
      'toolResponse': {'functionResponses': responses}
    });
  }

  Future<void> _finishTurn({bool interrupted = false}) async {
    final u = userText.trim();
    final mo = modelText.trim();
    final tools = _turnTools;
    userText = '';
    modelText = '';
    _turnTools = 0;
    if (u.isEmpty && mo.isEmpty && tools == 0) return;
    final t = VoiceTurn(u, interrupted && mo.isNotEmpty ? '$mo …' : mo, tools, interrupted: interrupted);
    turns.add(t);
    notifyListeners();
    try {
      await onTurn(t);
    } catch (e) {
      debugPrint('voice turn persist failed: $e');
    }
  }

  // ------------------------------------------------------------- lifecycle

  Future<void> _reconnect() async {
    if (_closing) return;
    if (_reconnects >= 3) return _fail('Lost connection to Gemini Live.');
    _reconnects++;
    _set(LiveStatus.reconnecting);
    final old = _ws;
    _ws = null;
    await _wsSub?.cancel();
    await old?.close();
    await Future<void>.delayed(Duration(milliseconds: 400 * _reconnects));
    if (!_closing) await _connect();
  }

  void _onClosed(String reason) {
    if (_closing || !active) return;
    final r = reason.toLowerCase();
    if (r.contains('quota') || r.contains('exceeded')) return _fail(const GeminiError(429, '').friendly);
    if (r.contains('api key') || r.contains('permission') || r.contains('unauthenticated')) {
      return _fail(const GeminiError(403, '').friendly);
    }
    if (!_ready && _resumeHandle == null) {
      return _fail(reason.isEmpty ? 'Gemini Live closed the connection.' : 'Gemini Live: $reason');
    }
    _reconnect();
  }

  void _set(LiveStatus s) {
    if (status == s || status == LiveStatus.ended || status == LiveStatus.error) return;
    status = s;
    notifyListeners();
  }

  void _fail(String message) {
    if (!active) return;
    error = message;
    status = LiveStatus.error;
    notifyListeners();
    _teardown();
  }

  /// Ends the conversation; any half-finished exchange is still saved.
  Future<void> end() async {
    if (_closing) return;
    await _finishTurn(interrupted: modelText.isNotEmpty);
    if (active) {
      status = LiveStatus.ended;
      notifyListeners();
    }
    await _teardown();
  }

  Future<void> _teardown() async {
    _closing = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _wsSub?.cancel();
    await _ws?.close();
    _ws = null;
    await audio.stop();
  }
}
