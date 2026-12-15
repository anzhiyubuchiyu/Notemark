import '../render/render_budget.dart';
import '../models/diagram.dart';
import 'mermaid_parser.dart';

/// 时序图解析：参与者、消息、注释与 loop/alt/opt/par/critical/break 块。
SequenceDiagram parseSequence(String source) {
  final List<String> lines = mermaidLines(source);
  final Map<String, SequenceParticipant> participants =
      <String, SequenceParticipant>{};
  final List<SequenceMessage> messages = <SequenceMessage>[];
  final List<SequenceNote> notes = <SequenceNote>[];
  final List<SequenceBlock> blocks = <SequenceBlock>[];
  final List<_BlockFrame> blockStack = <_BlockFrame>[];
  String? title;
  int order = 0;

  SequenceParticipant ensure(String id) => participants.putIfAbsent(
    id,
    () => SequenceParticipant(id: id, label: id),
  );

  for (int i = 1; i < lines.length; i++) {
    MermaidRenderBudget.check();
    final String line = lines[i].trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.toLowerCase().startsWith('title ')) {
      title = line.substring(6).trim();
      continue;
    }
    final RegExpMatch? participant = RegExp(
      r'^(participant|actor)\s+([A-Za-z0-9_\-]+)(?:\s+as\s+(.+))?$',
      caseSensitive: false,
    ).firstMatch(line);
    if (participant != null) {
      final String id = participant.group(2)!;
      final String label = (participant.group(3) ?? id).trim();
      participants[id] = SequenceParticipant(
        id: id,
        label: label,
        isActor: participant.group(1)!.toLowerCase() == 'actor',
      );
      continue;
    }

    final RegExpMatch? block = RegExp(
      r'^(loop|alt|opt|par|critical|break|rect)\s*(.*)$',
      caseSensitive: false,
    ).firstMatch(line);
    if (block != null) {
      blockStack.add(
        _BlockFrame(
          kind: block.group(1)!.toLowerCase(),
          label: block.group(2)?.trim() ?? '',
          startOrder: order,
        ),
      );
      continue;
    }
    if (line.toLowerCase() == 'else' ||
        line.toLowerCase().startsWith('else ')) {
      continue;
    }
    if (line.toLowerCase() == 'end') {
      if (blockStack.isNotEmpty) {
        final _BlockFrame frame = blockStack.removeLast();
        blocks.add(
          SequenceBlock(
            kind: frame.kind,
            label: frame.label,
            startOrder: frame.startOrder,
            endOrder: order,
          ),
        );
      }
      continue;
    }
    if (line.toLowerCase().startsWith('activate ') ||
        line.toLowerCase().startsWith('deactivate ') ||
        line.toLowerCase().startsWith('autonumber') ||
        line.toLowerCase().startsWith('box')) {
      continue;
    }

    final RegExpMatch? note = RegExp(
      r'^note\s+(right|left|over)\s+(?:of\s+)?([A-Za-z0-9_\-]+)(?:\s*,\s*([A-Za-z0-9_\-]+))?\s*:\s*(.*)$',
      caseSensitive: false,
    ).firstMatch(line);
    if (note != null) {
      final String participantId = note.group(2)!;
      ensure(participantId);
      if (note.group(3) != null) {
        ensure(note.group(3)!);
      }
      notes.add(
        SequenceNote(
          participantId: participantId,
          text: note.group(4) ?? '',
          position: note.group(1)!.toLowerCase(),
          order: order,
        ),
      );
      order++;
      continue;
    }

    final RegExpMatch? message = RegExp(
      r'^([A-Za-z0-9_]+)\s*(-->>|->>|--x|-x|--\)|-\)|->|-->)\s*([A-Za-z0-9_\+]+)\s*:\s*(.*)$',
    ).firstMatch(line);
    if (message != null) {
      final String from = message.group(1)!;
      String to = message.group(3)!;
      if (to.endsWith('+') || to.endsWith('-')) {
        to = to.substring(0, to.length - 1);
      }
      ensure(from);
      ensure(to);
      final String token = message.group(2)!;
      final SequenceMessageKind kind = switch (token) {
        '-->>' => SequenceMessageKind.dashedArrow,
        '->>' => SequenceMessageKind.solidArrow,
        '--x' || '-x' => SequenceMessageKind.cross,
        '--)' || '-)' => SequenceMessageKind.open,
        '-->' => SequenceMessageKind.dashedLine,
        _ => SequenceMessageKind.solidLine,
      };
      messages.add(
        SequenceMessage(
          from: from,
          to: to,
          text: message.group(4) ?? '',
          kind: kind,
          order: order,
        ),
      );
      order++;
      continue;
    }
  }

  if (participants.isEmpty && messages.isEmpty) {
    throw const MermaidParseException('时序图未包含参与者或消息。');
  }
  // 补齐消息中出现但未声明的参与者顺序。
  final List<SequenceParticipant> ordered = <SequenceParticipant>[];
  final Set<String> added = <String>{};
  for (final SequenceMessage message in messages) {
    MermaidRenderBudget.check();
    for (final String id in <String>[message.from, message.to]) {
      MermaidRenderBudget.check();
      if (added.add(id)) {
        ordered.add(ensure(id));
      }
    }
  }
  for (final SequenceParticipant participant in participants.values) {
    MermaidRenderBudget.check();
    if (added.add(participant.id)) {
      ordered.add(participant);
    }
  }

  return SequenceDiagram(
    participants: List<SequenceParticipant>.unmodifiable(ordered),
    messages: List<SequenceMessage>.unmodifiable(messages),
    notes: List<SequenceNote>.unmodifiable(notes),
    blocks: List<SequenceBlock>.unmodifiable(blocks),
    title: title,
  );
}

class _BlockFrame {
  _BlockFrame({
    required this.kind,
    required this.label,
    required this.startOrder,
  });

  final String kind;
  final String label;
  final int startOrder;
}
