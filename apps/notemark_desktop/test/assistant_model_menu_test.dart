import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_model_menu.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

AiProviderConfig _config({
  String model = 'deepseek-v4.1-flash',
  String effort = 'high',
  bool reasoningEnabled = true,
}) => AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: model,
  reasoningEffort: effort,
  reasoningEnabled: reasoningEnabled,
);

AiProviderProfile _profile(String id, String name, String model) =>
    AiProviderProfile(
      id: id,
      name: name,
      config: _config(model: model),
    );

Widget _harness({
  required AiProviderConfig config,
  required List<AiProviderProfile> profiles,
  required String activeId,
  required ValueChanged<String> onProfile,
  required ValueChanged<String> onLevel,
  required VoidCallback onSettings,
  VoidCallback? onRefresh,
  bool loading = false,
}) => MaterialApp(
  theme: NotemarkTheme.dark(),
  home: Scaffold(
    body: Center(
      child: AssistantModelMenu(
        config: config,
        profiles: profiles,
        activeProfileId: activeId,
        loadingProfiles: loading,
        onProfileSelected: onProfile,
        onReasoningLevelSelected: onLevel,
        onOpenSettings: onSettings,
        onRefresh: onRefresh ?? () {},
      ),
    ),
  ),
);

void main() {
  testWidgets('模型弹层展示当前档位与模型，并可切换到供应商列表', (WidgetTester tester) async {
    final List<String> selectedProfiles = <String>[];
    int settingsOpened = 0;
    await tester.pumpWidget(
      _harness(
        config: _config(),
        profiles: <AiProviderProfile>[
          _profile('buddy', 'buddy', 'deepseek-v4.1-flash'),
          _profile('gpt', 'gpt', 'gpt-5-codex'),
        ],
        activeId: 'buddy',
        onProfile: selectedProfiles.add,
        onLevel: (_) {},
        onSettings: () => settingsOpened += 1,
      ),
    );

    expect(find.text('high'), findsOneWidget);
    expect(find.text('buddy/deepseek-v4.1-flash'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('assistant-model-menu-row')),
    );
    await tester.pumpAndSettle();

    expect(find.text('选择模型'), findsOneWidget);
    expect(find.text('gpt-5-codex'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('assistant-model-profile-gpt')),
    );
    await tester.pump();
    expect(selectedProfiles, <String>['gpt']);

    await tester.tap(
      find.byKey(const ValueKey<String>('assistant-model-open-settings')),
    );
    expect(settingsOpened, 1);
  });

  testWidgets('拖动思考滑杆按档位回调，当前档位标签随预览更新', (WidgetTester tester) async {
    final List<String> levels = <String>[];
    await tester.pumpWidget(
      _harness(
        config: _config(),
        profiles: <AiProviderProfile>[
          _profile('buddy', 'buddy', 'deepseek-v4.1-flash'),
        ],
        activeId: 'buddy',
        onProfile: (_) {},
        onLevel: levels.add,
        onSettings: () {},
      ),
    );

    final Finder slider = find.byKey(
      const ValueKey<String>('assistant-reasoning-slider'),
    );
    final Rect rect = tester.getRect(slider);
    await tester.dragFrom(rect.center, Offset(rect.width / 2 - 4, 0));
    await tester.pumpAndSettle();

    expect(levels, isNotEmpty);
    expect(levels.last, 'max');
  });

  testWidgets('推理等级关闭时只给提示，不显示滑杆', (WidgetTester tester) async {
    await tester.pumpWidget(
      _harness(
        config: _config(reasoningEnabled: false),
        profiles: <AiProviderProfile>[
          _profile('buddy', 'buddy', 'deepseek-v4.1-flash'),
        ],
        activeId: 'buddy',
        onProfile: (_) {},
        onLevel: (_) {},
        onSettings: () {},
      ),
    );

    expect(find.text('推理等级已关闭，可在模型设置中开启。'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsNothing,
    );
  });

  test('档位标签原样展示档位值', () {
    expect(assistantReasoningLevelLabel('off'), 'off');
    expect(assistantReasoningLevelLabel('minimal'), 'minimal');
    expect(assistantReasoningLevelLabel('low'), 'low');
    expect(assistantReasoningLevelLabel('medium'), 'medium');
    expect(assistantReasoningLevelLabel('high'), 'high');
    expect(assistantReasoningLevelLabel('xhigh'), 'xhigh');
    expect(assistantReasoningLevelLabel('max'), 'max');
    expect(assistantReasoningLevelLabel('custom-level'), 'custom-level');
    expect(assistantReasoningLevelLabel('  high  '), 'high');
  });
}
