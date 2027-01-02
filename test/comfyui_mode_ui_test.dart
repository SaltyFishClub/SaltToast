import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/data/repositories/novelai_repository.dart';
import 'package:novelai_harness/data/services/comfyui_workflow_graph.dart';
import 'package:novelai_harness/data/services/config_service.dart';
import 'package:novelai_harness/data/services/novelai_service.dart';
import 'package:novelai_harness/ui/core/theme/app_theme.dart';
import 'package:novelai_harness/ui/features/studio/view_models/studio_view_model.dart';
import 'package:novelai_harness/ui/features/studio/widgets/generate_dock.dart';
import 'package:novelai_harness/ui/features/studio/widgets/parameters_page.dart';
import 'package:novelai_harness/ui/features/studio/widgets/prompts_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/localized_test_app.dart';

ComfyUiWorkflowPreset _sampleFluxPreset() {
  final graph = <String, Map<String, dynamic>>{
    '10': {
      'class_type': 'UNETLoader',
      'inputs': {'unet_name': 'flux1-dev.safetensors'},
    },
    '11': {
      'class_type': 'DualCLIPLoader',
      'inputs': {
        'clip_name1': 'clip_l.safetensors',
        'clip_name2': 't5xxl.safetensors',
      },
    },
    '12': {
      'class_type': 'VAELoader',
      'inputs': {'vae_name': 'ae.safetensors'},
    },
    '13': {
      'class_type': 'CLIPTextEncode',
      'inputs': {
        'text': 'hello',
        'clip': ['11', 0],
      },
    },
    '14': {
      'class_type': 'KSampler',
      'inputs': {
        'seed': 1,
        'steps': 20,
        'cfg': 3.5,
        'sampler_name': 'euler',
        'scheduler': 'simple',
        'denoise': 1.0,
        'model': ['10', 0],
        'positive': ['13', 0],
      },
    },
  };
  return ComfyUiWorkflowPreset(
    id: 'wf_flux',
    name: 'Flux Dev',
    apiGraph: graph,
    nodeLayouts: ComfyUiWorkflowGraph.ensureCompleteLayouts(graph, const {}),
    bindings: ComfyUiWorkflowGraph.detectBindings(graph),
    loras: const [
      ComfyUiLoraEntry(
        id: 'l1',
        name: 'anime_style.safetensors',
        strengthModel: 0.8,
        strengthClip: 0.7,
      ),
    ],
    createdAt: DateTime(2027),
    updatedAt: DateTime(2027),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StudioViewModel viewModel;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final configService = ConfigService.forTesting();
    await configService.loadConfig();
    viewModel = StudioViewModel(
      configService: configService,
      repository: NovelAiRepository(service: NovelAiService()),
    );
    // ComfyUI 模式：地址指向必然拒绝的本机端口，状态探测快速失败，
    // 不依赖任何真实网络服务
    await viewModel.updateConfig(
      viewModel.config.copyWith(
        comfyUiEnabled: true,
        comfyUiBaseUrl: 'http://127.0.0.1:9',
      ),
    );
  });

  Widget buildTestWidget(Widget child) {
    return buildLocalizedTestApp(
      locale: const Locale('zh'),
      theme: AppTheme.darkTheme,
      home: Scaffold(body: child),
    );
  }

  test('estimatedGenerationCost 在 ComfyUI 模式下恒为 0', () {
    expect(viewModel.isComfyUiMode, isTrue);
    expect(viewModel.estimatedGenerationCost, 0);
  });

  test('AppConfig ComfyUI 字段 copyWith 往返', () {
    final config = viewModel.config.copyWith(
      comfyUiEnabled: true,
      comfyUiBaseUrl: 'http://192.168.1.20:8188',
      comfyUiSampler: 'dpmpp_2m',
      comfyUiScheduler: 'karras',
    );
    expect(config.comfyUiEnabled, isTrue);
    expect(config.comfyUiBaseUrl, 'http://192.168.1.20:8188');
    expect(config.comfyUiSampler, 'dpmpp_2m');
    expect(config.comfyUiScheduler, 'karras');
  });

  test('ComfyUI 配置经 SharedPreferences 持久化往返', () async {
    final configService = ConfigService.forTesting();
    final config = (await configService.loadConfig()).copyWith(
      comfyUiEnabled: true,
      comfyUiBaseUrl: 'http://192.168.1.50:8188',
      comfyUiSampler: 'dpmpp_2m',
      comfyUiScheduler: 'exponential',
    );
    await configService.saveConfig(config);

    // 新实例重新加载，验证全部 ComfyUI 字段落盘不丢
    final reloaded = await ConfigService.forTesting().loadConfig();
    expect(reloaded.comfyUiEnabled, isTrue);
    expect(reloaded.comfyUiBaseUrl, 'http://192.168.1.50:8188');
    expect(reloaded.comfyUiSampler, 'dpmpp_2m');
    expect(reloaded.comfyUiScheduler, 'exponential');
  });

  test('ComfyUI 采样器/调度器默认为空 (跟随工作流)', () {
    expect(viewModel.comfyUi.sampler, isEmpty);
    expect(viewModel.comfyUi.scheduler, isEmpty);
    expect(viewModel.comfyUi.optionCatalog, isNull);
  });

  testWidgets('参数页 ComfyUI 模式：显示后端切换、工作流操作与连接卡，隐藏 NAI 模型与采样器', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildTestWidget(ParametersPage(viewModel: viewModel)),
    );
    await tester.pumpAndSettle();

    expect(find.text('ComfyUI'), findsAtLeastNWidgets(1));
    expect(find.text('捕获最近'), findsOneWidget);
    expect(find.text('导入'), findsOneWidget);

    // NovelAI 专属区块隐藏：模型选择 / Sampler 下拉 / 高级选项
    expect(find.text('模型'), findsNothing);
    expect(find.text('采样器'), findsNothing);
    expect(find.text('调度器'), findsNothing);
    expect(find.textContaining('连接 ComfyUI 后自动获取'), findsOneWidget);
  });

  testWidgets('参数页 ComfyUI 模式：同步工作流后动态展示模型组件、采样器调度器与 LoRA 栈', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 3600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final preset = _sampleFluxPreset();
    viewModel.comfyUi.setStoreDataForTesting(
      ComfyUiWorkflowStoreData(
        workflows: [preset],
        activeWorkflowId: preset.id,
      ),
    );
    await tester.runAsync(() => viewModel.comfyUi.setSampler('dpmpp_2m'));
    viewModel.comfyUi.setOptionCatalogForTesting(
      const ComfyUiOptionCatalog(
        samplers: ['euler', 'dpmpp_2m'],
        schedulers: ['normal', 'karras'],
        loras: ['anime_style.safetensors'],
        fieldOptions: {
          'UNETLoader::unet_name': ['flux1-dev.safetensors'],
          'DualCLIPLoader::clip_name1': ['clip_l.safetensors'],
          'DualCLIPLoader::clip_name2': ['t5xxl.safetensors'],
          'VAELoader::vae_name': ['ae.safetensors'],
        },
      ),
    );

    await tester.pumpWidget(
      buildTestWidget(ParametersPage(viewModel: viewModel)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Flux Dev'), findsOneWidget);
    expect(find.text('模型组件'), findsOneWidget);
    expect(find.text('UNET'), findsOneWidget);
    expect(find.text('Text Encoder 1'), findsOneWidget);
    expect(find.text('Text Encoder 2'), findsOneWidget);
    expect(find.text('VAE'), findsOneWidget);
    expect(find.text('采样器'), findsOneWidget);
    expect(find.text('调度器'), findsOneWidget);
    expect(find.text('跟随工作流'), findsOneWidget);
    expect(find.text('dpmpp_2m'), findsAtLeastNWidgets(1));
    expect(find.text('LoRA 组合'), findsOneWidget);
    expect(find.text('anime_style'), findsOneWidget);
  });

  testWidgets('参数页 NovelAI 模式：恢复模型选择与 Sampler 两栏', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(
      () => viewModel.updateConfig(
        viewModel.config.copyWith(comfyUiEnabled: false),
      ),
    );
    await tester.pumpWidget(
      buildTestWidget(ParametersPage(viewModel: viewModel)),
    );
    await tester.pumpAndSettle();

    expect(find.text('模型'), findsOneWidget);
    expect(find.text('采样器'), findsOneWidget);
    expect(find.text('http://127.0.0.1:9'), findsNothing);
    expect(find.textContaining('ComfyUI 未连接'), findsNothing);
  });

  testWidgets('提示词页 ComfyUI 模式：隐藏质量词、UC 预设与多角色定位页签', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildTestWidget(PromptsPage(viewModel: viewModel)));
    await tester.pumpAndSettle();

    expect(find.textContaining('质量标签'), findsNothing);
    expect(find.textContaining('UC 预设'), findsNothing);
    expect(find.textContaining('透明背景'), findsNothing);
    expect(find.text('多角色提示词'), findsNothing);
  });

  testWidgets('提示词页 NovelAI 模式：恢复质量词与 UC 预设工具条', (WidgetTester tester) async {
    await tester.runAsync(
      () => viewModel.updateConfig(
        viewModel.config.copyWith(comfyUiEnabled: false),
      ),
    );
    await tester.pumpWidget(buildTestWidget(PromptsPage(viewModel: viewModel)));
    await tester.pumpAndSettle();

    expect(find.text('质量标签: 标准'), findsOneWidget);
    expect(find.text('UC 预设: 强力'), findsNWidgets(2));
  });

  testWidgets('生成坞 ComfyUI 模式：账号栏换成 ComfyUI 状态行', (WidgetTester tester) async {
    await tester.pumpWidget(
      buildTestWidget(GenerateDock(viewModel: viewModel)),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('ComfyUI'), findsAtLeastNWidgets(1));
    expect(find.text('http://127.0.0.1:9'), findsOneWidget);
    expect(find.text('生成图片'), findsOneWidget);
    expect(find.textContaining('Anlas'), findsNothing);
  });
}
