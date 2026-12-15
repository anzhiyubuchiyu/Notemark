import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

http.Response _json(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

void main() {
  test('请求设备码并解析授权信息', () async {
    final MockClient client = MockClient((http.Request request) async {
      expect(request.url.path, '/api/accounts/deviceauth/usercode');
      return _json(<String, dynamic>{
        'device_auth_id': 'device-1',
        'user_code': 'ABCD-1234',
        'verification_uri': 'https://auth.openai.com/codex/device',
        'interval': 5,
        'expires_in': 600,
      });
    });
    final ChatGptAuthService service =
        ChatGptAuthService(client: client);
    final ChatGptDeviceCode code = await service.requestDeviceCode();
    expect(code.deviceAuthId, 'device-1');
    expect(code.userCode, 'ABCD-1234');
    expect(code.intervalSeconds, 5);
    expect(code.expiresInSeconds, 600);
    await service.close();
  });

  test('轮询在 pending 后取得访问令牌', () async {
    var polls = 0;
    final MockClient client = MockClient((http.Request request) async {
      if (request.url.path == '/api/accounts/deviceauth/token') {
        polls++;
        if (polls < 3) {
          return _json(<String, dynamic>{}, 428);
        }
        return _json(<String, dynamic>{
          'access_token': 'token-1',
          'refresh_token': 'refresh-1',
          'expires_in': 3600,
        });
      }
      throw StateError('unexpected ${request.url.path}');
    });
    final ChatGptAuthService service =
        ChatGptAuthService(client: client);
    final ChatGptAuthResult result = await service.pollToken(
      const ChatGptDeviceCode(
        deviceAuthId: 'device-1',
        userCode: 'ABCD',
        verificationUri: 'https://auth.openai.com/codex/device',
        intervalSeconds: 1,
        expiresInSeconds: 60,
      ),
      intervalOverride: Duration.zero,
    );
    expect(polls, 3);
    expect(result.accessToken, 'token-1');
    expect(result.refreshToken, 'refresh-1');
    expect(result.expired, isFalse);
    await service.close();
  });

  test('授权码换令牌', () async {
    final MockClient client = MockClient((http.Request request) async {
      if (request.url.path == '/api/accounts/deviceauth/token') {
        return _json(<String, dynamic>{
          'authorization_code': 'code-1',
          'code_verifier': 'verifier-1',
        });
      }
      if (request.url.path == '/oauth/token') {
        final Map<String, dynamic> body =
            jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['code'], 'code-1');
        expect(body['code_verifier'], 'verifier-1');
        return _json(<String, dynamic>{
          'access_token': 'token-2',
          'refresh_token': 'refresh-2',
          'expires_in': 3600,
        });
      }
      throw StateError('unexpected ${request.url.path}');
    });
    final ChatGptAuthService service =
        ChatGptAuthService(client: client);
    final ChatGptAuthResult result = await service.pollToken(
      const ChatGptDeviceCode(
        deviceAuthId: 'device-1',
        userCode: 'ABCD',
        verificationUri: 'https://auth.openai.com/codex/device',
        intervalSeconds: 1,
        expiresInSeconds: 60,
      ),
      intervalOverride: Duration.zero,
    );
    expect(result.accessToken, 'token-2');
    await service.close();
  });

  test('过期与错误文案', () async {
    final MockClient expired = MockClient(
      (http.Request request) async => _json(<String, dynamic>{}, 404),
    );
    final ChatGptAuthService expiredService =
        ChatGptAuthService(client: expired);
    await expectLater(
      expiredService.pollToken(
        const ChatGptDeviceCode(
          deviceAuthId: 'd',
          userCode: 'u',
          verificationUri: 'https://auth.openai.com/codex/device',
          intervalSeconds: 1,
          expiresInSeconds: 60,
        ),
        intervalOverride: Duration.zero,
      ),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          'ChatGPT 登录已过期',
        ),
      ),
    );

    final MockClient failed = MockClient(
      (http.Request request) async => _json(<String, dynamic>{}, 500),
    );
    final ChatGptAuthService failedService =
        ChatGptAuthService(client: failed);
    await expectLater(
      failedService.pollToken(
        const ChatGptDeviceCode(
          deviceAuthId: 'd',
          userCode: 'u',
          verificationUri: 'https://auth.openai.com/codex/device',
          intervalSeconds: 1,
          expiresInSeconds: 60,
        ),
        intervalOverride: Duration.zero,
      ),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          contains('令牌交换失败'),
        ),
      ),
    );
  });

  test('无效数据被拒绝', () async {
    final MockClient client = MockClient(
      (http.Request request) async => http.Response('not-json', 200),
    );
    final ChatGptAuthService service =
        ChatGptAuthService(client: client);
    await expectLater(
      service.requestDeviceCode(),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          'ChatGPT 授权服务返回无效数据。',
        ),
      ),
    );
    await service.close();
  });
}