/// 长期记忆类型：模块、事实、偏好与决定。
///
/// 对话消息与工具调用不是记忆；长期记忆由主模型通过 remember_memory
/// 自主保存已确认的事实、偏好与决定。
enum AssistantMemoryKind {
  module('module'),
  fact('fact'),
  preference('preference'),
  decision('decision');

  const AssistantMemoryKind(this.wireName);

  final String wireName;

  static AssistantMemoryKind fromWire(String? value) {
    for (final AssistantMemoryKind kind in values) {
      if (kind.wireName == value) {
        return kind;
      }
    }
    return AssistantMemoryKind.fact;
  }
}

/// 文件引用使用项目相对路径。文件存在性与链接边界由宿主在写入时核验。
bool isProjectFileRef(String ref) {
  if (!ref.startsWith('code:')) return false;
  final path = ref.substring(5);
  return !path.contains(_invalidFileRefCharacters) &&
      path
          .split('/')
          .every((part) => part.isNotEmpty && part != '.' && part != '..');
}

final _invalidFileRefCharacters = RegExp(r'[\\:\x00-\x1F\x7F]');

/// 用户确认的历史记录。[objectRefs] 将用户的决定或约定关联到项目文件。
class AssistantMemoryRecord {
  const AssistantMemoryRecord({
    required this.id,
    required this.conversationId,
    required this.kind,
    required this.module,
    required this.text,
    required this.createdMs,
    this.entities = const <String>[],
    this.objectRefs = const <String>[],
    this.turnId = '',
    this.projectId = '',
    this.manualAssignment = false,
  });

  final String id;

  /// 发起这条记忆写入的会话 id。主对话与团队 lead 会话用会话 id，子代理用
  /// `<父会话 id>--sub--<子代理 id>`；空值表示没有绑定会话的历史记忆。
  final String conversationId;
  final AssistantMemoryKind kind;
  final String module;
  final String text;
  final int createdMs;

  /// 记忆正文里的自由实体名称，用于提及与共现。
  final List<String> entities;

  /// 文件引用采用 code:仓库相对路径。
  final List<String> objectRefs;
  final String turnId;
  final String projectId;
  final bool manualAssignment;

  AssistantMemoryRecord copyWith({
    String? module,
    String? text,
    List<String>? entities,
    List<String>? objectRefs,
    String? projectId,
    bool? manualAssignment,
  }) => AssistantMemoryRecord(
    id: id,
    conversationId: conversationId,
    kind: kind,
    module: module ?? this.module,
    text: text ?? this.text,
    createdMs: createdMs,
    entities: entities ?? this.entities,
    objectRefs: objectRefs ?? this.objectRefs,
    turnId: turnId,
    projectId: projectId ?? this.projectId,
    manualAssignment: manualAssignment ?? this.manualAssignment,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'conversationId': conversationId,
    'kind': kind.wireName,
    'module': module,
    'text': text,
    'createdMs': createdMs,
    'entities': entities,
    'objectRefs': objectRefs,
    'turnId': turnId,
    'projectId': projectId,
    'manualAssignment': manualAssignment,
  };

  factory AssistantMemoryRecord.fromJson(Map<String, dynamic> json) =>
      AssistantMemoryRecord(
        id: (json['id'] as String?) ?? '',
        conversationId: (json['conversationId'] as String?) ?? '',
        kind: AssistantMemoryKind.fromWire(json['kind'] as String?),
        module: (json['module'] as String?) ?? '',
        text: (json['text'] as String?) ?? '',
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
        entities: <String>[
          for (final Object? entity
              in (json['entities'] as List<dynamic>?) ?? <dynamic>[])
            if (entity is String && entity.trim().isNotEmpty) entity.trim(),
        ],
        objectRefs: <String>[
          for (final Object? objectRef
              in (json['objectRefs'] as List<dynamic>?) ?? <dynamic>[])
            if (objectRef is String && isProjectFileRef(objectRef.trim()))
              objectRef.trim(),
        ],
        turnId: json['turnId'] as String? ?? '',
        projectId: json['projectId'] as String? ?? '',
        manualAssignment: json['manualAssignment'] == true,
      );
}

/// 记忆检索命中及可回查证据。
class AssistantMemorySearchMatch {
  const AssistantMemorySearchMatch({
    required this.record,
    required this.score,
    required this.matchedFields,
    required this.matchedTerms,
    required this.snippetField,
    required this.snippet,
  });
  final AssistantMemoryRecord record;
  final int score;
  final List<String> matchedFields;
  final List<String> matchedTerms;
  final String snippetField;
  final String snippet;
  Map<String, dynamic> toJson() => <String, dynamic>{
    for (final MapEntry<String, dynamic> entry in record.toJson().entries)
      if (entry.key != 'text') entry.key: entry.value,
    'score': score,
    'matchedFields': matchedFields,
    'matchedTerms': matchedTerms,
    'snippetField': snippetField,
    'snippet': snippet,
  };
}

/// 子代理子会话 id 的分隔符：`<父会话 id>--sub--<子代理 id>`。
const String assistantSubAgentSessionSeparator = '--sub--';

/// 会话 id 的真实归属会话：子代理子会话归到它的父会话，其它会话返回自身。
///
/// 记忆绑定的是发起写入的会话：子代理写入绑定自己的子会话，读侧按归属会话
/// 还原项目、标题与会话删除范围。
String memoryConversationOwnerId(String conversationId) {
  final int index = conversationId.indexOf(assistantSubAgentSessionSeparator);
  return index <= 0 ? conversationId : conversationId.substring(0, index);
}

/// 记忆模块的完整路径规范形式：反斜杠换成正斜杠，去掉首尾分隔符与空段。
String normalizeMemoryModulePath(String path) => path
    .replaceAll('\\', '/')
    .split('/')
    .map((String part) => part.trim())
    .where((String part) => part.isNotEmpty)
    .join('/');

/// 记忆模块：项目内的一棵模块树节点，模块行由模型初始化产出。
///
/// 模块名是模块树中的完整路径（父级以 `/` 分隔）；记忆只能挂到模块树上
/// 已有的路径，挂不上时归入该项目的「未分类」（构图时合成，不落库）。
class AssistantMemoryModule {
  const AssistantMemoryModule({
    required this.id,
    required this.name,
    required this.updatedMs,
    this.projectId = '',
    this.summary = '',
    this.objectRefs = const <String>[],
  });

  final String id;

  /// 模块完整路径，例如 `研发/编辑器`。
  final String name;

  final int updatedMs;

  /// 所属项目；空值表示未归属任何项目的模块行。
  final String projectId;

  /// 一句话说明该模块负责什么；空值表示还没有说明。
  final String summary;

  /// 该模块归类的代码对象 id（如 `code:lib/persist/session_store.dart`）；这些关联只用于记忆侧导航，不表示实现关系。
  final List<String> objectRefs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'updatedMs': updatedMs,
    'projectId': projectId,
    'summary': summary,
    'objectRefs': objectRefs,
  };

  AssistantMemoryModule copyWith({
    String? name,
    int? updatedMs,
    String? projectId,
    String? summary,
    List<String>? objectRefs,
  }) => AssistantMemoryModule(
    id: id,
    name: name ?? this.name,
    updatedMs: updatedMs ?? this.updatedMs,
    projectId: projectId ?? this.projectId,
    summary: summary ?? this.summary,
    objectRefs: objectRefs ?? this.objectRefs,
  );
}
