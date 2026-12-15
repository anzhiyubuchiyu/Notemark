import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

/// 基于回环 IPv4 端口的单实例互斥与参数转发。
class LoopbackSingleInstance implements SingleInstancePort {
  LoopbackSingleInstance(this.dataRoot);

  final String dataRoot;
  ServerSocket? _server;
  final StreamController<List<String>> _forwarded =
      StreamController<List<String>>.broadcast();

  int get port => 45100 + (dataRoot.toLowerCase().hashCode.abs() % 400);

  @override
  Stream<List<String>> get forwardedArguments => _forwarded.stream;

  @override
  Future<bool> acquire() async {
    try {
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
        shared: false,
      );
      _server = server;
      server.listen(_handleConnection, onError: (Object _) {});
      return true;
    } on SocketException {
      return false;
    }
  }

  Future<void> forward(List<String> arguments) async {
    try {
      final Socket socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 600),
      );
      socket.writeln('ARGS ${jsonEncode(arguments)}');
      await socket.flush();
      await socket.close();
      socket.destroy();
    } on SocketException {
      // 目标实例已退出，忽略。
    }
  }

  void _handleConnection(Socket socket) {
    final StringBuffer buffer = StringBuffer();
    socket.listen(
      (List<int> data) {
        buffer.write(utf8.decode(data, allowMalformed: true));
      },
      onDone: () {
        final String text = buffer.toString().trim();
        if (text.startsWith('ARGS ')) {
          final Object? decoded = jsonDecode(text.substring(5));
          if (decoded is List) {
            _forwarded.add(<String>[
              for (final Object? item in decoded) '$item',
            ]);
          }
        }
        socket.destroy();
      },
      onError: (Object _) => socket.destroy(),
      cancelOnError: true,
    );
  }

  @override
  Future<void> release() async {
    await _server?.close();
    _server = null;
    await _forwarded.close();
  }
}
