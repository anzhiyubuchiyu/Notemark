/// 附件引用（仅元数据，不含文件正文）。
class AssistantAttachmentReference {
  const AssistantAttachmentReference({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.byteSize,
    this.sha256 = '',
  });

  final String id;
  final String name;
  final String mimeType;
  final int byteSize;
  final String sha256;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'mimeType': mimeType,
    'byteSize': byteSize,
    'sha256': sha256,
  };

  factory AssistantAttachmentReference.fromJson(Map<String, dynamic> json) =>
      AssistantAttachmentReference(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        mimeType: (json['mimeType'] as String?) ?? '',
        byteSize: (json['byteSize'] as num?)?.toInt() ?? 0,
        sha256: (json['sha256'] as String?) ?? '',
      );
}

/// 视觉模型输入；保留 MIME 和原始字节的 Base64 编码以便会话复现。
class AssistantImage {
  const AssistantImage({
    required this.mimeType,
    required this.dataBase64,
    this.name = '',
  });
  final String mimeType, dataBase64, name;
  String get dataUrl => 'data:$mimeType;base64,$dataBase64';
  Map<String, dynamic> toJson() => <String, dynamic>{
    'mimeType': mimeType,
    'dataBase64': dataBase64,
    if (name.isNotEmpty) 'name': name,
  };
  factory AssistantImage.fromJson(Map<String, dynamic> json) => AssistantImage(
    mimeType: json['mimeType'] as String? ?? 'image/png',
    dataBase64: json['dataBase64'] as String? ?? '',
    name: json['name'] as String? ?? '',
  );
}
