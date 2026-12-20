import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Error from the Gemini API, classified for the fallback chain.
class GeminiError implements Exception {
  final int status; // HTTP status, or -1 network, -2 timeout, -3 protocol
  final String message;
  const GeminiError(this.status, this.message);

  bool get isQuota => status == 429;
  bool get isAuth => status == 401 || status == 403 || (status == 400 && message.contains('API key'));
  bool get isNetwork => status == -1 || status == -2;

  /// Worth trying another model / transport.
  bool get canFallback => isQuota || status == 404 || status == 500 || status == 503 || status == -2 || status == -3;

  String get friendly {
    if (isAuth) return 'The Gemini API key was rejected. Check it in Settings.';
    if (isQuota) return 'Gemini quota reached for now. Try again later or switch model in Settings.';
    if (isNetwork) return 'No connection to Gemini. Your request was handled offline where possible.';
    if (status == 503) return 'Gemini is busy right now. Please try again in a moment.';
    return 'Gemini error ($status).';
  }

  @override
  String toString() => 'GeminiError($status): $message';
}

const _host = 'generativelanguage.googleapis.com';

/// Minimal REST client for `models.generateContent` (dart:io only).
class GeminiRest {
  GeminiRest({HttpClient? client}) : _http = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
  final HttpClient _http;

  Future<Map<String, dynamic>> generate({
    required String apiKey,
    required String model,
    required Map<String, Object?> body,
    Duration timeout = const Duration(seconds: 60),
    int retries = 1,
  }) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await _once(apiKey, model, body).timeout(timeout);
      } on TimeoutException {
        if (attempt >= retries) throw const GeminiError(-2, 'Request timed out');
      } on SocketException catch (e) {
        throw GeminiError(-1, e.message);
      } on HandshakeException catch (e) {
        throw GeminiError(-1, e.message);
      } on GeminiError catch (e) {
        // Retry transient server errors once with backoff; quota/404 go to fallback.
        if (attempt >= retries || !(e.status == 503 || e.status == 500)) rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 900 * (attempt + 1)));
    }
  }

  Future<Map<String, dynamic>> _once(String apiKey, String model, Map<String, Object?> body) async {
    final uri = Uri.https(_host, '/v1beta/models/$model:generateContent');
    final req = await _http.postUrl(uri);
    req.headers.contentType = ContentType.json;
    req.headers.set('x-goog-api-key', apiKey); // header, never in the URL
    req.add(utf8.encode(jsonEncode(body)));
    final res = await req.close();
    final text = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) {
      var msg = text.isEmpty ? 'HTTP ${res.statusCode}' : text;
      try {
        msg = ((jsonDecode(text) as Map)['error'] as Map)['message'] as String;
      } catch (_) {}
      throw GeminiError(res.statusCode, msg);
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  /// Cheap connectivity/key check (does not consume generate quota).
  Future<bool> verifyKey(String apiKey, String model) async {
    try {
      final req = await _http.getUrl(Uri.https(_host, '/v1beta/models/$model'));
      req.headers.set('x-goog-api-key', apiKey);
      final res = await req.close().timeout(const Duration(seconds: 15));
      await res.drain<void>();
      if (res.statusCode == 200) return true;
      throw GeminiError(res.statusCode, 'Key check failed');
    } on SocketException catch (e) {
      throw GeminiError(-1, e.message);
    } on TimeoutException {
      throw const GeminiError(-2, 'timeout');
    }
  }
}

/// Result of a Live session turn.
class LiveResult {
  final String text;
  final int toolCalls;
  const LiveResult(this.text, this.toolCalls);
}

/// Gemini Live API (BidiGenerateContent over WebSocket) used as a fallback
/// transport when `generateContent` is out of quota or unavailable.
///
/// Live models only emit audio, so we request an output transcription and use
/// that text (spoken locally with system TTS). Audio bytes are discarded.
class GeminiLive {
  Future<LiveResult> run({
    required String apiKey,
    required String model,
    required String systemInstruction,
    required List<Map<String, Object?>> functionDeclarations,
    required List<Map<String, Object?>> turns,
    required Future<Map<String, Object?>> Function(String name, Map<String, Object?> args) onTool,
    void Function(String partial)? onPartial,
    Duration timeout = const Duration(seconds: 75),
  }) async {
    const url = 'wss://$_host/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent';
    WebSocket ws;
    try {
      // Key goes in a header, never in the URL.
      ws = await WebSocket.connect(url, headers: {'x-goog-api-key': apiKey}).timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const GeminiError(-2, 'Live connect timeout');
    } on SocketException catch (e) {
      throw GeminiError(-1, e.message);
    } on WebSocketException catch (e) {
      throw GeminiError(-3, e.message);
    }

    final done = Completer<LiveResult>();
    final transcript = StringBuffer();
    var tools = 0;
    var setup = false;
    var pendingTools = 0;

    void finish() {
      if (!done.isCompleted) done.complete(LiveResult(transcript.toString().trim(), tools));
    }

    void fail(GeminiError e) {
      if (!done.isCompleted) done.completeError(e);
    }

    ws.add(jsonEncode({
      'setup': {
        'model': 'models/$model',
        'generationConfig': {
          'responseModalities': ['AUDIO'],
        },
        'outputAudioTranscription': <String, Object?>{},
        'systemInstruction': {
          'parts': [
            {'text': systemInstruction}
          ]
        },
        'tools': [
          {'functionDeclarations': functionDeclarations}
        ],
      }
    }));

    final sub = ws.listen((raw) async {
      final Map<String, dynamic> m;
      try {
        m = jsonDecode(raw is String ? raw : utf8.decode(raw as List<int>)) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      if (m.containsKey('setupComplete') && !setup) {
        setup = true;
        ws.add(jsonEncode({
          'clientContent': {'turns': turns, 'turnComplete': true}
        }));
        return;
      }
      final call = m['toolCall'] as Map<String, dynamic>?;
      if (call != null) {
        final fcs = (call['functionCalls'] as List).cast<Map<String, dynamic>>();
        pendingTools += fcs.length;
        final responses = <Map<String, Object?>>[];
        for (final fc in fcs) {
          tools++;
          final name = fc['name'] as String;
          final args = (fc['args'] as Map?)?.cast<String, Object?>() ?? const {};
          Map<String, Object?> out;
          try {
            out = await onTool(name, args);
          } catch (e) {
            out = {'error': e.toString()};
          }
          responses.add({'id': fc['id'], 'name': name, 'response': out});
        }
        pendingTools -= fcs.length;
        ws.add(jsonEncode({
          'toolResponse': {'functionResponses': responses}
        }));
        return;
      }
      final sc = m['serverContent'] as Map<String, dynamic>?;
      if (sc != null) {
        final tr = (sc['outputTranscription'] as Map?)?['text'] as String?;
        if (tr != null && tr.isNotEmpty) {
          transcript.write(tr);
          onPartial?.call(transcript.toString());
        }
        final parts = ((sc['modelTurn'] as Map?)?['parts'] as List?) ?? const [];
        for (final p in parts) {
          final t = (p as Map)['text'];
          if (t is String && p['thought'] != true) transcript.write(t);
        }
        if (sc['turnComplete'] == true && pendingTools == 0) finish();
      }
      if (m['goAway'] != null) fail(const GeminiError(-3, 'Live session ended by server'));
    }, onError: (Object e) => fail(GeminiError(-3, e.toString())), onDone: () {
      if (!done.isCompleted) {
        final reason = ws.closeReason ?? '';
        if (transcript.isNotEmpty || tools > 0) {
          finish();
        } else {
          fail(GeminiError(reason.contains('quota') ? 429 : -3, 'Live closed: ${ws.closeCode} $reason'));
        }
      }
    });

    try {
      return await done.future.timeout(timeout);
    } on TimeoutException {
      if (transcript.isNotEmpty || tools > 0) return LiveResult(transcript.toString().trim(), tools);
      throw const GeminiError(-2, 'Live response timeout');
    } finally {
      await sub.cancel();
      await ws.close();
    }
  }
}
