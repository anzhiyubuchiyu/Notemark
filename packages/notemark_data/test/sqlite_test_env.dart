import 'dart:io';

/// 测试用临时数据目录。
Directory createTempDataRoot() {
  return Directory.systemTemp.createTempSync('notemark_test_');
}
