import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection.dart';
import 'package:notemark_desktop/features/remote_files/remote_file_client.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_providers.dart';
import 'package:notemark_desktop/features/remote_files/remote_transfer_service.dart';

class _Interrupted extends Fake
    implements RemoteFileClient, RemoteTransferResume {
  final offsets = <int>[];
  final buffer = <int>[];
  @override
  Future<int?> remoteSize(String path) async => buffer.length;
  @override
  Future<String> uploadResumable(
    String localPath,
    String remotePath, {
    int startOffset = 0,
    void Function(int)? onProgress,
  }) async {
    offsets.add(startOffset);
    final data = await File(localPath).readAsBytes();
    if (startOffset == 0) buffer.clear();
    buffer.addAll(data.sublist(startOffset, offsets.length == 1 ? 2 : null));
    onProgress?.call(buffer.length);
    if (offsets.length == 1) throw const RemoteFileException('中断');
    return remotePath;
  }

  @override
  Future<void> downloadResumable(
    String remotePath,
    String localPath, {
    int startOffset = 0,
    void Function(int)? onProgress,
  }) async {
    offsets.add(startOffset);
    final first = offsets.length == 1 && buffer.isNotEmpty;
    final data = buffer.sublist(startOffset, first ? 2 : null);
    await File(localPath).writeAsBytes(
      data,
      mode: startOffset == 0 ? FileMode.write : FileMode.append,
    );
    onProgress?.call(startOffset + data.length);
    if (first) throw const RemoteFileException('中断');
  }
}

void main() {
  late Directory root;
  late ProviderContainer container;
  late _Interrupted client;
  late File local;
  late RemoteTransferService service;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('remote-transfer-');
    addTearDown(() => root.delete(recursive: true));
    local = File('${root.path}/test.bin');
    client = _Interrupted();
    container = ProviderContainer();
    addTearDown(container.dispose);
    service = container.read(remoteTransferServiceProvider);
  });
  Future<int> transfer(
    RemoteTransferDirection direction, {
    bool exclusive = false,
  }) => service.transfer(
    client: client,
    direction: direction,
    localPath: local.path,
    remotePath: '/remote.bin',
    exclusiveUpload: exclusive,
  );
  test('上传和下载仅从本次传输已写入的偏移量重试', () async {
    const data = [1, 2, 3, 4, 5];
    await local.writeAsBytes(data);
    expect(await transfer(RemoteTransferDirection.upload), data.length);
    expect(client.offsets, [0, 2]);
    expect(client.buffer, data);
    client.offsets.clear();
    await local.writeAsBytes([9, 9, 9, 9, 9]);
    expect(await transfer(RemoteTransferDirection.download), data.length);
    expect(client.offsets, [0, 2]);
    expect(await local.readAsBytes(), data);
    expect(
      container.read(remoteTransfersProvider).every((task) => task.completed),
      isTrue,
    );
  });
  test('零字节下载也能完成，任务从进度区移除', () async {
    expect(await transfer(RemoteTransferDirection.download), 0);
    expect(await local.length(), 0);
    expect(container.read(remoteTransfersProvider).single.done, isTrue);
  });
  test('不能保证新建时拒绝上传，已有文件不变', () async {
    client.buffer.addAll([1, 2]);
    await local.writeAsBytes([9, 9]);
    await expectLater(
      transfer(RemoteTransferDirection.upload, exclusive: true),
      throwsA(isA<RemoteFileException>()),
    );
    expect(client.offsets, isEmpty);
    expect(client.buffer, [1, 2]);
    expect(container.read(remoteTransfersProvider).single.failed, isTrue);
  });
}
