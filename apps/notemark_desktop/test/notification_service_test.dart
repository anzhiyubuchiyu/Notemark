import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/notification_service.dart';

void main() {
  final NotificationService service = NotificationService.instance;

  setUp(service.debugReset);
  tearDown(service.debugReset);

  test('应用在前台可见时不推送通知', () async {
    service.debugMarkReady();
    service.foregroundProbe = () async => true;
    int sent = 0;
    service.senderOverride = (String title, String body) async => sent++;
    await service.show(title: 'AI 任务完成', body: '助手已回复');
    expect(sent, 0);
  });

  test('应用在后台（最小化或隐藏到托盘）且开关开启时推送', () async {
    service.debugMarkReady();
    service.foregroundProbe = () async => false;
    int sent = 0;
    service.senderOverride = (String title, String body) async => sent++;
    await service.show(title: 'AI 任务完成', body: '助手已回复');
    expect(sent, 1);
  });

  test('系统通知开关关闭时不推送', () async {
    service.debugMarkReady();
    service.foregroundProbe = () async => false;
    int sent = 0;
    service.senderOverride = (String title, String body) async => sent++;
    await service.show(title: 'AI 任务完成', body: '助手已回复', enabled: false);
    expect(sent, 0);
  });

  test('正文为空时不推送', () async {
    service.debugMarkReady();
    service.foregroundProbe = () async => false;
    int sent = 0;
    service.senderOverride = (String title, String body) async => sent++;
    await service.show(title: 'AI 任务完成', body: '');
    expect(sent, 0);
  });
}
