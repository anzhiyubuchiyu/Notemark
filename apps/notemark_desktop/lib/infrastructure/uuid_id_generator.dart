import 'package:uuid/uuid.dart';
import 'package:notemark_core/notemark_core.dart';

/// UUID v4 标识生成器。
class UuidIdGenerator implements IdGeneratorPort {
  const UuidIdGenerator();

  static const Uuid _uuid = Uuid();

  @override
  String newId() => _uuid.v4();
}
