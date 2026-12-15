import 'package:meta/meta.dart';

/// 附件引用：指向本机文件。
@immutable
class AttachmentReference {
  const AttachmentReference({
    required this.fileId,
    this.name,
    this.mimeType,
    this.byteSize,
    this.localPath,
    this.sha256,
    this.width,
    this.height,
  });

  final String fileId;
  final String? name;
  final String? mimeType;
  final int? byteSize;
  final String? localPath;
  final String? sha256;
  final double? width;
  final double? height;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'fileId': fileId,
        'name': name,
        'mimeType': mimeType,
        'byteSize': byteSize,
        'localPath': localPath,

        'sha256': sha256,
        'width': width,
        'height': height,
      };

  factory AttachmentReference.fromJson(Map<String, dynamic> json) => AttachmentReference(
        fileId: json['fileId'] as String,
        name: json['name'] as String?,
        mimeType: json['mimeType'] as String?,
        byteSize: json['byteSize'] is int ? json['byteSize'] as int : null,
        localPath: json['localPath'] as String?,

        sha256: json['sha256'] as String?,
        width: json['width'] is num ? json['width'] as num > 0 ? (json['width'] as num).toDouble() : null : null,
        height: json['height'] is num ? (json['height'] as num).toDouble() : null,
      );
}