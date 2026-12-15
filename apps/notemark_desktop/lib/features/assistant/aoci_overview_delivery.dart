import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const _confirmationKey = 'host_delivery_confirmation';
const _attestationKey = 'model_cognition_attestation';
const _receiptVersion = 'overview-delivery-receipt/v1';
const _chunkReceiptVersion = 'overview-chunk-receipt/v1';
const _chunkSeparator = '\n<<<AOCI_OVERVIEW_CHUNK_BODY/v1>>>\n';
const _metadataHeading = 'AOCI Overview Metadata:\n';
const _beginPrefix = '<<<AOCI_OVERVIEW_BODY_BEGIN/v1 scope=';
final _beginMarkerPattern = RegExp(
  '^${RegExp.escape(_beginPrefix)}([a-z_]+)>>>\\n',
);

String _endMarker(String scope) =>
    '<<<AOCI_OVERVIEW_BODY_END/v1 scope=$scope>>>\n';
String? _requestedScope(Map<String, dynamic> arguments) {
  final scope = arguments['scope'] ?? 'all';
  return scope is String ? scope : null;
}

bool _matchesScope(String requested, String effective) =>
    requested == effective ||
    (requested == 'all' && effective == 'repository_full');

bool _proofRequested(Map<String, dynamic> arguments) =>
    arguments.containsKey(_confirmationKey) ||
    arguments[_attestationKey] != null;

bool _startsDelivery(Map<String, dynamic> arguments) =>
    arguments['check_only'] != true &&
    arguments['cursor'] == null &&
    !_proofRequested(arguments);

typedef _Receipt = ({String scope, int bytes, String digest});

/// Tracks received Overview frames for one AOCI MCP session.
/// Pass the map returned by [argumentsFor] and the raw MCP result to [observe].
final class AociOverviewDelivery {
  final _requestGenerations = Expando<int>();
  int _generation = 0;
  _Receipt? _receipt;
  _ChunkDelivery? _chunks;

  Map<String, dynamic> argumentsFor(Map<String, dynamic> arguments) {
    final result = Map<String, dynamic>.of(arguments)..remove(_confirmationKey);
    final receipt = _receipt;
    if (receipt != null &&
        _proofRequested(arguments) &&
        arguments['check_only'] != true &&
        arguments['cursor'] == null &&
        arguments['delta_since'] == null &&
        receipt.scope == _requestedScope(arguments)) {
      result[_confirmationKey] = {
        'version': _receiptVersion,
        'body_bytes': receipt.bytes,
        'body_sha256': receipt.digest,
        'end_marker_observed': true,
      };
    }
    if (_startsDelivery(result)) {
      _generation++;
      _receipt = null;
      _chunks = null;
    }
    _requestGenerations[result] = _generation;
    return result;
  }

  void observe(Map<String, dynamic> arguments, Map<String, dynamic> response) {
    final generation = _requestGenerations[arguments];
    if ((generation != null && generation != _generation) ||
        arguments['check_only'] == true ||
        _proofRequested(arguments)) {
      return;
    }
    _receipt = null;
    final text = _responseText(response);
    final cursor = arguments['cursor'];
    if (cursor == null) _chunks = null;
    if (text == null) {
      _chunks = null;
      return;
    }
    if (cursor == null && text.startsWith(_metadataHeading)) {
      final scope = _requestedScope(arguments);
      if (scope != null) _receipt = _observeFull(text, scope);
      return;
    }
    final chunk = _OverviewChunk.parse(text);
    if (chunk == null) {
      _chunks = null;
      return;
    }
    if (cursor == null) {
      final scope = _requestedScope(arguments);
      if (scope != null) _chunks = _ChunkDelivery.start(chunk, scope);
    }
    final chain = _chunks;
    if (chain == null || !chain.accept(chunk, cursor)) {
      _chunks = null;
      return;
    }
    if (chunk.completed) {
      _receipt = chain.receipt();
      _chunks = null;
    }
  }

  _Receipt? _observeFull(String text, String requestedScope) {
    if (!text.startsWith(_metadataHeading)) return null;
    final separator = text.indexOf('\n\n$_beginPrefix');
    if (separator < _metadataHeading.length) return null;
    final metadata = <String, String>{};
    for (final line
        in text.substring(_metadataHeading.length, separator).split('\n')) {
      final delimiter = line.indexOf(': ');
      if (delimiter < 0) continue;
      final key = line.substring(0, delimiter);
      if (metadata.containsKey(key)) return null;
      metadata[key] = line.substring(delimiter + 2);
    }
    if (metadata['request_mode'] != 'full' ||
        metadata['delivery_mode'] != 'full' ||
        metadata['completed'] != 'true' ||
        metadata['continuation_required'] != 'false' ||
        metadata['full_text_included'] != 'true' ||
        metadata['server_delivery_complete'] != 'true' ||
        metadata['delivery_receipt_version'] != _receiptVersion ||
        (metadata['requested_scope'] ?? requestedScope) != requestedScope) {
      return null;
    }
    final frame = text.substring(separator + 2);
    final scope = _beginMarkerPattern.firstMatch(frame)?.group(1);
    if (scope == null || (metadata['effective_scope'] ?? scope) != scope) {
      return null;
    }
    final endMarker = _endMarker(scope);
    final end = frame.lastIndexOf('\n$endMarker');
    if (end < 0) return null;
    final bytes = utf8.encode(frame.substring(0, end + 1 + endMarker.length));
    final digest = sha256.convert(bytes).toString();
    if (metadata['body_utf8_bytes'] != '${bytes.length}' ||
        metadata['body_sha256'] != digest) {
      return null;
    }
    return (scope: requestedScope, bytes: bytes.length, digest: digest);
  }
}

class _OverviewChunk {
  _OverviewChunk(this.metadata, this.bytes);

  final Map<String, dynamic> metadata;
  final List<int> bytes;

  bool get completed => metadata['completed'] == true;

  static _OverviewChunk? parse(String text) {
    final headerEnd = text.indexOf('\n');
    if (headerEnd < 0 || !text.startsWith(_chunkSeparator, headerEnd)) {
      return null;
    }
    final Object? metadata;
    try {
      metadata = jsonDecode(text.substring(0, headerEnd));
    } on FormatException {
      return null;
    }
    if (metadata is! Map<String, dynamic> ||
        metadata['receipt_version'] != _chunkReceiptVersion ||
        metadata['request_mode'] != 'full' ||
        metadata['delivery_mode'] != 'chunked_full') {
      return null;
    }
    final bytes = utf8.encode(
      text.substring(headerEnd + _chunkSeparator.length),
    );
    if (bytes.isEmpty ||
        metadata['chunk_body_bytes'] != bytes.length ||
        metadata['chunk_sha256'] != sha256.convert(bytes).toString()) {
      return null;
    }
    return _OverviewChunk(metadata, bytes);
  }
}

class _ChunkDelivery {
  _ChunkDelivery(
    this.requestedScope,
    this.scope,
    this.indexSha,
    this.count,
    this.chunkTokens,
    this.bodyBytes,
    this.bodySha,
    this.entryCount,
  );

  final String requestedScope;
  final String scope;
  final String indexSha;
  final int count;
  final int chunkTokens;
  final int bodyBytes;
  final String bodySha;
  final int entryCount;
  final _body = BytesBuilder(copy: false);
  int _index = 0;
  int _lastOrdinal = 0;
  String? _nextCursor;

  static _ChunkDelivery? start(_OverviewChunk chunk, String requestedScope) {
    final metadata = chunk.metadata;
    final scope = metadata['scope'];
    final indexSha = metadata['index_sha256'];
    final count = metadata['chunk_count'];
    final chunkTokens = metadata['chunk_tokens'];
    final bodyBytes = metadata['body_utf8_bytes'];
    final bodySha = metadata['body_sha256'];
    final entryCount = metadata['entry_count'];
    if (scope is! String ||
        !_matchesScope(requestedScope, scope) ||
        indexSha is! String ||
        count is! int ||
        count < 1 ||
        chunkTokens is! int ||
        chunkTokens < 1 ||
        bodyBytes is! int ||
        bodyBytes < 1 ||
        bodySha is! String ||
        entryCount is! int ||
        entryCount < 0 ||
        !utf8.decode(chunk.bytes).startsWith('$_beginPrefix$scope>>>\n')) {
      return null;
    }
    return _ChunkDelivery(
      requestedScope,
      scope,
      indexSha,
      count,
      chunkTokens,
      bodyBytes,
      bodySha,
      entryCount,
    );
  }

  bool accept(_OverviewChunk chunk, Object? cursor) {
    final metadata = chunk.metadata;
    final next = metadata['next_cursor'];
    final first = metadata['first_entry_ordinal'];
    final last = metadata['last_entry_ordinal'];
    final completed = _index + 1 == count;
    if (cursor != _nextCursor ||
        metadata['chunk_index'] != _index + 1 ||
        metadata['chunk_count'] != count ||
        metadata['chunk_tokens'] != chunkTokens ||
        metadata['scope'] != scope ||
        metadata['index_sha256'] != indexSha ||
        metadata['completed'] != completed ||
        metadata['continuation_required'] == completed ||
        metadata['continuation_required'] is! bool ||
        metadata['completed_marker'] != completed ||
        next is! String ||
        next.isEmpty != completed ||
        (!completed && next == cursor) ||
        first is! int ||
        last is! int ||
        !(first == 0 && last == 0 && _index == 0 ||
            first == _lastOrdinal + 1 && last >= first && last <= entryCount) ||
        _body.length + chunk.bytes.length > bodyBytes) {
      return false;
    }
    if (completed &&
        (last != entryCount ||
            metadata['host_delivery_confirmation_version'] != _receiptVersion ||
            metadata['challenge_index_sha256'] != indexSha ||
            metadata['challenge_entry_count'] != entryCount ||
            !utf8.decode(chunk.bytes).endsWith(_endMarker(scope)))) {
      return false;
    }
    _body.add(chunk.bytes);
    _index++;
    _lastOrdinal = last;
    _nextCursor = next;
    return true;
  }

  _Receipt? receipt() {
    final bytes = _body.takeBytes();
    final digest = sha256.convert(bytes).toString();
    if (bytes.length != bodyBytes || digest != bodySha) return null;
    return (scope: requestedScope, bytes: bytes.length, digest: digest);
  }
}

String? _responseText(Map<String, dynamic> response) {
  final content = response['content'];
  if (response['isError'] == true || content is! List || content.length != 1) {
    return null;
  }
  final item = content.single;
  if (item is! Map || item['type'] != 'text') return null;
  final text = item['text'];
  return text is String ? text : null;
}
