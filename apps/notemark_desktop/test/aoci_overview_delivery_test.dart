import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/aoci_overview_delivery.dart';

const _begin = '<<<AOCI_OVERVIEW_BODY_BEGIN/v1 scope=all>>>\n';
const _end = '<<<AOCI_OVERVIEW_BODY_END/v1 scope=all>>>\n';
const _body = '$_begin甲😀\n乙\n$_end';
const _bodySha =
    '3097daf369dc84fad464bc646c306c87e6b5557925cbbe86ab2a21946bc26c90';
const _proof = <String, dynamic>{'model_cognition_attestation': {}};

Map<String, dynamic> _result(String text) => <String, dynamic>{
  'content': [
    {'type': 'text', 'text': text},
  ],
};

const _indexSha =
    'b6e9ca3b614b19dbd94314198196f5207a38b59e36841331dbd47ec2a57d6163';
const _cursor = 'v2:session:next';

Map<String, dynamic> _chunk(int index) {
  final first = index == 1;
  final body = first ? '$_begin甲😀\n' : '乙\n$_end';
  final metadata = {
    'receipt_version': 'overview-chunk-receipt/v1',
    'request_mode': 'full',
    'delivery_mode': 'chunked_full',
    'index_sha256': _indexSha,
    'scope': 'all',
    'chunk_tokens': 7000,
    'chunk_index': index,
    'chunk_count': 2,
    'first_entry_ordinal': index,
    'last_entry_ordinal': index,
    'chunk_body_bytes': first ? 52 : 46,
    'chunk_sha256': first
        ? 'f5e789f38bfe0bb336b10e15d60ecea1f75e011b7362ce36cdb6b57d53c15aaf'
        : 'c7c13a3c11726c932464e1a71f6feed753d0653820d4db1c72b2ba731d8ebafc',
    'next_cursor': first ? _cursor : '',
    'completed': !first,
    'continuation_required': first,
    'completed_marker': !first,
    if (first) ...{
      'entry_count': 2,
      'body_utf8_bytes': 98,
      'body_sha256': _bodySha,
    } else ...{
      'challenge_index_sha256': _indexSha,
      'challenge_entry_count': 2,
      'host_delivery_confirmation_version': 'overview-delivery-receipt/v1',
    },
  };
  return _result(
    '${jsonEncode(metadata)}\n<<<AOCI_OVERVIEW_CHUNK_BODY/v1>>>\n$body',
  );
}

Map<String, dynamic> _full([String body = _body]) =>
    _result('''AOCI Overview Metadata:
request_mode: full
delivery_mode: full
completed: true
continuation_required: false
full_text_included: true
body_utf8_bytes: 98
body_sha256: $_bodySha
server_delivery_complete: true
delivery_receipt_version: overview-delivery-receipt/v1
effective_scope: all

${body}cognition_level_message: Loaded.
''');

void main() {
  test('a fresh request supersedes earlier and still-pending deliveries', () {
    final delivery = AociOverviewDelivery();
    final originalRequest = delivery.argumentsFor(const {});
    delivery.observe(originalRequest, _full());
    expect(
      delivery.argumentsFor(_proof),
      contains('host_delivery_confirmation'),
    );

    final older = delivery.argumentsFor(const {});
    expect(delivery.argumentsFor(_proof), _proof);

    final newer = delivery.argumentsFor(const {});
    delivery.observe(newer, _result('AOCI delivery stopped.'));
    delivery.observe(older, _full());
    expect(delivery.argumentsFor(_proof), _proof);
  });
  test('confirms an ordered sequence of rc2 chunks once all bytes arrive', () {
    final delivery = AociOverviewDelivery();
    delivery.observe(delivery.argumentsFor(const {}), _chunk(1));
    expect(delivery.argumentsFor(_proof), _proof);
    final next = delivery.argumentsFor(const {'cursor': _cursor});
    expect(next, const {'cursor': _cursor});
    delivery.observe(next, _chunk(2));
    final receipt = delivery.argumentsFor(_proof)['host_delivery_confirmation'];
    expect(receipt, {
      'version': 'overview-delivery-receipt/v1',
      'body_bytes': 98,
      'body_sha256': _bodySha,
      'end_marker_observed': true,
    });
  });
  test('requires the first chunk and the exact continuation cursor', () {
    final delivery = AociOverviewDelivery();
    delivery.observe(
      delivery.argumentsFor(const {'cursor': _cursor}),
      _chunk(2),
    );
    expect(delivery.argumentsFor(_proof), _proof);

    delivery.observe(delivery.argumentsFor(const {}), _chunk(1));
    delivery.observe(
      delivery.argumentsFor(const {'cursor': 'wrong-cursor'}),
      _chunk(2),
    );
    expect(delivery.argumentsFor(_proof), _proof);
  });

  test('withholds a receipt for modified bytes or a missing end marker', () {
    final delivery = AociOverviewDelivery();
    delivery.observe(
      delivery.argumentsFor(const {}),
      _full(_body.replaceFirst('甲', '丙')),
    );
    expect(delivery.argumentsFor(_proof), _proof);

    delivery.observe(
      delivery.argumentsFor(const {}),
      _full(_body.replaceFirst(_end, '')),
    );
    expect(delivery.argumentsFor(_proof), _proof);
  });

  test('confirms observed UTF-8 body only when proof is requested', () {
    final delivery = AociOverviewDelivery();
    const supplied = <String, dynamic>{
      ..._proof,
      'host_delivery_confirmation': {'body_bytes': 0},
    };
    expect(delivery.argumentsFor(supplied), _proof);

    final request = delivery.argumentsFor(const {});
    expect(request, isEmpty);
    delivery.observe(request, _full());
    expect(delivery.argumentsFor(supplied), {
      ..._proof,
      'host_delivery_confirmation': {
        'version': 'overview-delivery-receipt/v1',
        'body_bytes': 98,
        'body_sha256': _bodySha,
        'end_marker_observed': true,
      },
    });
  });
}
