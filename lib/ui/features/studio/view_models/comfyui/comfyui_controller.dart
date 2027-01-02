import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:novelai_harness/core/diagnostics/diagnostic_logger.dart';
import 'package:novelai_harness/core/utils/json_read_helpers.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/data/models/novelai_models.dart';
import 'package:novelai_harness/data/models/picked_file_payload.dart';
import 'package:novelai_harness/data/repositories/novelai_repository.dart';
import 'package:novelai_harness/data/services/comfyui_service.dart';
import 'package:novelai_harness/data/services/comfyui_workflow_graph.dart';
import 'package:novelai_harness/data/services/comfyui_workflow_store.dart';
import 'package:novelai_harness/data/services/config_service.dart';
import 'package:novelai_harness/data/services/local_file_picker_service.dart';
import 'package:novelai_harness/data/services/notification_history_service.dart';
import 'package:novelai_harness/l10n/app_localizations.dart';
import 'package:novelai_harness/ui/core/async_request_guard.dart';
import 'package:novelai_harness/ui/core/safe_change_notifier_mixin.dart';
import 'package:novelai_harness/ui/features/studio/view_models/canvas/canvas_mode_controller.dart';
import 'package:novelai_harness/ui/features/studio/view_models/streaming_controllers.dart';

/// ComfyUI 模式领域控制器的宿主最小接口。
abstract interface class ComfyUiHost {
  AppConfig get config;
  NaiGenerationParams get params;
  AppLocalizations get l10n;
  bool get isViewingLatest;
  bool get isViewingGeneratingPreview;
  LiveProgressController get liveProgressController;

  void setGenerating(bool value, {bool? followPreview});
  void setStatusMessage(String? message);
  void clearErrorMessage();
  void applySeedMutationBefore();
  void applySeedMutationAfter(int generatedSeed);
  void replaceParamsQuietly(NaiGenerationParams next);
  void applyGeneratedImage(
    NaiGeneratedImage image, {
    required bool wasViewingLatest,
  });
  Future<void> updateConfig(AppConfig newConfig);
  void reportError(
    String message, {
    AppNoticeSource source = AppNoticeSource.comfyUi,
    bool notify = true,
  });
}

/// ComfyUI 原生模式独立领域控制器：
/// 管理原生服务器探活、工作流模板持久化与一键捕获/导入、动态模型组件（Checkpoint / UNET / TE / VAE）
/// 与 LoRA 组合栈、交互式工作流画布状态、以及基于 WebSocket `/ws` 的实时进度/预览/真中断出图管线。
class ComfyUiController extends ChangeNotifier with SafeChangeNotifierMixin {
  ComfyUiController({
    required this._host,
    required this._repository,
    this._canvasMode,
    ComfyUiWorkflowStore? workflowStore,
    LocalFilePickerService? filePickerService,
  }) : _workflowStore = workflowStore ?? ComfyUiWorkflowStore(),
       _filePickerService =
           filePickerService ?? LocalFilePickerService.instance {
    _canvasMode?.addListener(_onCanvasModeChanged);
  }

  static const Duration _historyPollInterval = Duration(milliseconds: 1500);
  static const Duration _waitTimeout = Duration(minutes: 15);
  static final math.Random _random = math.Random();

  final ComfyUiHost _host;
  final NovelAiRepository _repository;
  final CanvasModeController? _canvasMode;
  final ComfyUiWorkflowStore _workflowStore;
  final LocalFilePickerService _filePickerService;
  final AsyncRequestGuard _statusGuard = AsyncRequestGuard();
  final AsyncRequestGuard _optionsGuard = AsyncRequestGuard();

  ComfyUiService? _service;
  ComfyUiServerInfo? _serverInfo;
  ComfyUiConnectionStatus _status = ComfyUiConnectionStatus.disconnected;
  String? _lastError;
  ComfyUiOptionCatalog? _options;

  ComfyUiWorkflowStoreData _storeData = ComfyUiWorkflowStoreData.empty;
  bool _storeLoaded = false;
  Future<void>? _storeLoadFuture;
  bool _isCapturingWorkflow = false;
  bool _isImportingWorkflow = false;

  // WebSocket 实时执行态（供工作流画布高亮与进度展示消费）
  String? _activePromptId;
  String? _executingNodeId;
  Set<String> _cachedNodeIds = const {};
  String? _errorNodeId;
  String? _errorNodeMessage;
  int _executingNodeStep = 0;
  int _executingNodeMaxSteps = 0;

  bool _abortRequested = false;
  Completer<void>? _abortCompleter;

  void _onCanvasModeChanged() {
    if (isAlive) notifyListeners();
  }

  // ------------------------- 只读状态访问 -------------------------

  ComfyUiConnectionStatus get connectionStatus => _status;
  ComfyUiServerInfo? get serverInfo => _serverInfo;
  String? get lastError => _lastError;
  ComfyUiOptionCatalog? get optionCatalog => _options;

  List<ComfyUiWorkflowPreset> get workflows => _storeData.workflows;
  ComfyUiWorkflowPreset? get activeWorkflow => _storeData.activeWorkflow;
  List<ComfyUiLoraComboPreset> get loraCombos => _storeData.loraCombos;
  bool get isCapturingWorkflow => _isCapturingWorkflow;
  bool get isImportingWorkflow => _isImportingWorkflow;

  /// 当前主画布是否处于交互式工作流画布模式
  bool get isViewingWorkflowCanvas =>
      _canvasMode?.isViewingComfyWorkflow ?? false;

  void openWorkflowCanvas() {
    _canvasMode?.enter(CanvasInteractionMode.comfyWorkflow);
  }

  void closeWorkflowCanvas() {
    _canvasMode?.exit(CanvasInteractionMode.comfyWorkflow);
  }

  void toggleWorkflowCanvas() {
    if (isViewingWorkflowCanvas) {
      closeWorkflowCanvas();
    } else {
      openWorkflowCanvas();
    }
  }

  /// 当前激活工作流的全部有向数据连线（供工作流画布贝塞尔连线绘制）
  List<ComfyUiGraphEdge> get activeWorkflowEdges {
    final wf = activeWorkflow;
    if (wf == null) return const [];
    return ComfyUiWorkflowGraph.extractEdges(wf.apiGraph);
  }

  /// 当前激活工作流中自动检测到的模型组件槽位（Checkpoint / UNET / TE / VAE）
  List<ComfyUiModelComponentSlot> get activeModelComponents {
    final wf = activeWorkflow;
    if (wf == null) return const [];
    return ComfyUiWorkflowGraph.detectModelComponents(
      wf.apiGraph,
      wf.nodeLayouts,
    );
  }

  String? get activePromptId => _activePromptId;
  String? get executingNodeId => _executingNodeId;
  Set<String> get cachedNodeIds => _cachedNodeIds;
  String? get errorNodeId => _errorNodeId;
  String? get errorNodeMessage => _errorNodeMessage;
  int get executingNodeStep => _executingNodeStep;
  int get executingNodeMaxSteps => _executingNodeMaxSteps;

  String get sampler => _host.config.comfyUiSampler;
  String get scheduler => _host.config.comfyUiScheduler;

  Future<void> setSampler(String value) =>
      _host.updateConfig(_host.config.copyWith(comfyUiSampler: value));

  Future<void> setScheduler(String value) =>
      _host.updateConfig(_host.config.copyWith(comfyUiScheduler: value));

  /// 配置变化且关闭 ComfyUI 模式时重置连接快照并退出工作流画布。
  void resetDisconnectedState() {
    _statusGuard.invalidate();
    _optionsGuard.invalidate();
    _status = ComfyUiConnectionStatus.disconnected;
    _serverInfo = null;
    _clearExecutionHighlights();
    _canvasMode?.exit(CanvasInteractionMode.comfyWorkflow);
    notifyListeners();
  }

  /// ComfyUI 相关配置字段（如采样器/调度器/地址）变更时通知局部面板刷新。
  void notifyConfigChanged() => notifyListeners();

  ComfyUiService _ensureService() {
    final effective = ComfyUiService.normalizeBaseUrl(
      _host.config.comfyUiBaseUrl,
    );
    final existing = _service;
    if (existing != null && existing.baseUrl == effective) return existing;
    existing?.close();
    return _service = ComfyUiService(baseUrl: effective);
  }

  /// 懒加载本地持久化的工作流模板与 LoRA 组合（幂等单飞）。
  Future<void> ensureWorkflowStoreLoaded() {
    if (_storeLoaded) return Future<void>.value();
    return _storeLoadFuture ??= _loadStoreInternal();
  }

  Future<void> _loadStoreInternal() async {
    try {
      final loaded = await _workflowStore.load();
      if (!isAlive) return;
      _storeData = loaded;
      _storeLoaded = true;
      notifyListeners();
    } finally {
      _storeLoadFuture = null;
    }
  }

  Future<void> _persistStore(ComfyUiWorkflowStoreData next) async {
    _storeData = next;
    _storeLoaded = true;
    notifyListeners();
    await _workflowStore.save(next);
  }

  Set<String> _extraOptionNodeClasses() {
    final wf = activeWorkflow;
    if (wf == null) return const {};
    final components = ComfyUiWorkflowGraph.detectModelComponents(
      wf.apiGraph,
      wf.nodeLayouts,
    );
    return {for (final c in components) c.classType};
  }

  // ------------------------- 服务探测与选项拉取 -------------------------

  /// 刷新 ComfyUI 原生服务器状态 (`/system_stats`) 与当前工作流所需选项目录 (`/object_info`)。
  Future<void> refreshStatus() async {
    if (!_host.config.comfyUiEnabled) {
      resetDisconnectedState();
      return;
    }
    await ensureWorkflowStoreLoaded();
    if (!isAlive || !_host.config.comfyUiEnabled) return;

    final token = _statusGuard.next();
    _optionsGuard.invalidate();
    _status = ComfyUiConnectionStatus.connecting;
    notifyListeners();
    try {
      final info = await _ensureService().fetchServerInfo();
      if (!isAlive ||
          !_statusGuard.isCurrent(token) ||
          !_host.config.comfyUiEnabled) {
        return;
      }
      _serverInfo = info;
      _status = ComfyUiConnectionStatus.connected;
      _lastError = null;
      await refreshOptions();
      if (!isAlive || !_statusGuard.isCurrent(token)) return;
    } on ComfyUiException catch (e) {
      if (!isAlive || !_statusGuard.isCurrent(token)) return;
      _serverInfo = null;
      _status = ComfyUiConnectionStatus.disconnected;
      _lastError = e.message;
    } finally {
      if (_statusGuard.isCurrent(token)) {
        notifyListeners();
      }
    }
  }

  /// 重新拉取 ComfyUI 可用采样器、调度器、LoRA 及当前工作流模型组件清单。
  Future<void> refreshOptions() async {
    if (!_host.config.comfyUiEnabled) {
      _optionsGuard.invalidate();
      return;
    }
    final token = _optionsGuard.next();
    try {
      final fetched = await _ensureService().fetchOptionCatalog(
        extraNodeClasses: _extraOptionNodeClasses(),
      );
      if (!isAlive ||
          !_optionsGuard.isCurrent(token) ||
          !_host.config.comfyUiEnabled) {
        return;
      }
      _options = fetched;
      notifyListeners();
    } on ComfyUiException catch (error, stackTrace) {
      DiagnosticLogger.logError(
        scope: 'ComfyUiController',
        operation: 'refreshOptions',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 测试钩子：直接注入模拟的选项目录 (绕过网络)
  @visibleForTesting
  void setOptionCatalogForTesting(ComfyUiOptionCatalog? catalog) {
    _options = catalog;
    notifyListeners();
  }

  /// 测试钩子：直接注入模拟的工作流模板快照 (绕过磁盘)
  @visibleForTesting
  void setStoreDataForTesting(ComfyUiWorkflowStoreData data) {
    _storeData = data;
    _storeLoaded = true;
    notifyListeners();
  }

  /// 切换 ComfyUI 模式开关 (经 updateConfig 统一持久化并触发状态探测)
  Future<void> setMode(bool enabled) async {
    if (_host.config.comfyUiEnabled == enabled) return;
    await _host.updateConfig(_host.config.copyWith(comfyUiEnabled: enabled));
  }

  // ------------------------- 工作流模板捕获 / 导入 / 管理 -------------------------

  /// 从 ComfyUI 服务器 `GET /history` 一键捕获最近一次运行的工作流并设为当前激活模板。
  Future<ComfyUiWorkflowPreset?> captureLatestWorkflow() async {
    if (_isCapturingWorkflow) return null;
    await ensureWorkflowStoreLoaded();
    if (!isAlive) return null;

    _isCapturingWorkflow = true;
    notifyListeners();
    try {
      final id = _generateId('wf');
      final preset = await _ensureService().captureLatestWorkflow(id: id);
      if (!isAlive) return null;

      _status = ComfyUiConnectionStatus.connected;
      _lastError = null;
      await _addAndActivateWorkflow(preset);
      unawaited(refreshOptions());
      return preset;
    } on ComfyUiException catch (e) {
      if (isAlive) {
        _lastError = e.message;
        _host.reportError(e.message);
      }
      return null;
    } finally {
      _isCapturingWorkflow = false;
      if (isAlive) notifyListeners();
    }
  }

  /// 通过文件选择器导入 ComfyUI 生成的 PNG 图片或 API JSON 文件。
  Future<ComfyUiWorkflowPreset?> importWorkflowFromPicker() async {
    if (_isImportingWorkflow) return null;
    await ensureWorkflowStoreLoaded();
    if (!isAlive) return null;

    _isImportingWorkflow = true;
    notifyListeners();
    try {
      final picked = await _filePickerService.pickFile(
        type: PickedFileKind.custom,
        allowedExtensions: const ['png', 'json'],
        loadBytes: true,
      );
      if (!isAlive || picked == null || picked.bytes == null) return null;
      return await importWorkflowBytes(picked.bytes!, fileName: picked.name);
    } finally {
      _isImportingWorkflow = false;
      if (isAlive) notifyListeners();
    }
  }

  /// 直接从 PNG 或 API JSON 字节导入工作流模板并激活。
  Future<ComfyUiWorkflowPreset?> importWorkflowBytes(
    Uint8List bytes, {
    String? fileName,
  }) async {
    await ensureWorkflowStoreLoaded();
    if (!isAlive) return null;
    try {
      final stem = _fileStem(fileName);
      final preset = ComfyUiWorkflowGraph.extractPresetFromBytes(
        bytes,
        id: _generateId('wf'),
        fallbackName: stem,
      );
      await _addAndActivateWorkflow(preset);
      if (_status == ComfyUiConnectionStatus.connected) {
        unawaited(refreshOptions());
      }
      return preset;
    } on ComfyUiException catch (e) {
      if (isAlive) {
        _host.reportError(e.message);
      }
      return null;
    }
  }

  Future<void> _addAndActivateWorkflow(ComfyUiWorkflowPreset preset) async {
    final nextList = <ComfyUiWorkflowPreset>[preset, ..._storeData.workflows];
    await _persistStore(
      _storeData.copyWith(workflows: nextList, activeWorkflowId: preset.id),
    );
  }

  Future<void> selectWorkflow(String workflowId) async {
    if (_storeData.activeWorkflowId == workflowId) return;
    if (!_storeData.workflows.any((w) => w.id == workflowId)) return;
    _clearExecutionHighlights();
    await _persistStore(_storeData.copyWith(activeWorkflowId: workflowId));
    if (_status == ComfyUiConnectionStatus.connected) {
      unawaited(refreshOptions());
    }
  }

  Future<void> renameWorkflow(String workflowId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    await _updateWorkflowById(
      workflowId,
      (wf) => wf.copyWith(name: trimmed, updatedAt: DateTime.now()),
    );
  }

  Future<void> deleteWorkflow(String workflowId) async {
    final nextList = _storeData.workflows
        .where((w) => w.id != workflowId)
        .toList(growable: false);
    final nextActive = _storeData.activeWorkflowId == workflowId
        ? (nextList.isNotEmpty ? nextList.first.id : null)
        : _storeData.activeWorkflowId;
    await _persistStore(
      _storeData.copyWith(
        workflows: nextList,
        activeWorkflowId: nextActive,
        clearActiveWorkflowId: nextActive == null,
      ),
    );
    if (_status == ComfyUiConnectionStatus.connected && nextActive != null) {
      unawaited(refreshOptions());
    }
  }

  // ------------------------- 模型组件、槽位绑定与标量覆写 -------------------------

  /// 切换当前工作流的指定模型组件（Checkpoint / UNET / TE / VAE）；空串表示跟随工作流默认值。
  Future<void> setModelOverride(String overrideKey, String value) async {
    final wf = activeWorkflow;
    if (wf == null) return;
    final nextOverrides = Map<String, String>.from(wf.modelOverrides);
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      nextOverrides.remove(overrideKey);
    } else {
      nextOverrides[overrideKey] = trimmed;
    }
    await _updateWorkflowById(
      wf.id,
      (current) => current.copyWith(
        modelOverrides: nextOverrides,
        updatedAt: DateTime.now(),
      ),
    );
  }

  /// 更新当前工作流的能力槽位绑定（供工作流画布点选重绑使用）。
  Future<void> updateActiveBindings(
    ComfyUiWorkflowBindings nextBindings,
  ) async {
    final wf = activeWorkflow;
    if (wf == null) return;
    await _updateWorkflowById(
      wf.id,
      (current) =>
          current.copyWith(bindings: nextBindings, updatedAt: DateTime.now()),
    );
  }

  /// 更新当前工作流中任意节点的标量输入覆写（供工作流画布内联调参使用）。
  Future<void> setScalarOverride(String compositeKey, Object? value) async {
    final wf = activeWorkflow;
    if (wf == null) return;
    final nextOverrides = Map<String, Object?>.from(wf.scalarOverrides);
    if (value == null) {
      nextOverrides.remove(compositeKey);
    } else {
      nextOverrides[compositeKey] = value;
    }
    await _updateWorkflowById(
      wf.id,
      (current) => current.copyWith(
        scalarOverrides: nextOverrides,
        updatedAt: DateTime.now(),
      ),
    );
  }

  // ------------------------- 动态 LoRA 栈与组合预设 -------------------------

  Future<void> addLora(String loraName) async {
    final wf = activeWorkflow;
    final trimmed = loraName.trim();
    if (wf == null || trimmed.isEmpty) return;
    final entry = ComfyUiLoraEntry(id: _generateId('lora'), name: trimmed);
    await _updateWorkflowById(
      wf.id,
      (current) => current.copyWith(
        loras: [...current.loras, entry],
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> updateLora(ComfyUiLoraEntry updated) async {
    final wf = activeWorkflow;
    if (wf == null) return;
    final nextLoras = [
      for (final item in wf.loras) item.id == updated.id ? updated : item,
    ];
    await _updateWorkflowById(
      wf.id,
      (current) =>
          current.copyWith(loras: nextLoras, updatedAt: DateTime.now()),
    );
  }

  Future<void> removeLora(String loraId) async {
    final wf = activeWorkflow;
    if (wf == null) return;
    final nextLoras = wf.loras
        .where((l) => l.id != loraId)
        .toList(growable: false);
    await _updateWorkflowById(
      wf.id,
      (current) =>
          current.copyWith(loras: nextLoras, updatedAt: DateTime.now()),
    );
  }

  /// 将当前工作流的 LoRA 栈保存为可复用组合预设。
  Future<void> saveLoraCombo(String name) async {
    final wf = activeWorkflow;
    final trimmed = name.trim();
    if (wf == null || trimmed.isEmpty || wf.loras.isEmpty) return;
    final combo = ComfyUiLoraComboPreset(
      id: _generateId('lcombo'),
      name: trimmed,
      loras: List<ComfyUiLoraEntry>.unmodifiable(wf.loras),
      updatedAt: DateTime.now(),
    );
    await _persistStore(
      _storeData.copyWith(loraCombos: [combo, ..._storeData.loraCombos]),
    );
  }

  /// 将指定 LoRA 组合预设载入当前工作流（替换当前栈，赋予独立条目 ID）。
  Future<void> applyLoraCombo(String comboId) async {
    final wf = activeWorkflow;
    if (wf == null) return;
    ComfyUiLoraComboPreset? found;
    for (final c in _storeData.loraCombos) {
      if (c.id == comboId) {
        found = c;
        break;
      }
    }
    if (found == null) return;
    final cloned = [
      for (final item in found.loras) item.copyWith(id: _generateId('lora')),
    ];
    await _updateWorkflowById(
      wf.id,
      (current) => current.copyWith(loras: cloned, updatedAt: DateTime.now()),
    );
  }

  Future<void> deleteLoraCombo(String comboId) async {
    final next = _storeData.loraCombos
        .where((c) => c.id != comboId)
        .toList(growable: false);
    await _persistStore(_storeData.copyWith(loraCombos: next));
  }

  Future<void> _updateWorkflowById(
    String workflowId,
    ComfyUiWorkflowPreset Function(ComfyUiWorkflowPreset current) transform,
  ) async {
    var changed = false;
    final nextList = [
      for (final wf in _storeData.workflows)
        if (wf.id == workflowId)
          (() {
            changed = true;
            return transform(wf);
          })()
        else
          wf,
    ];
    if (!changed) return;
    await _persistStore(_storeData.copyWith(workflows: nextList));
  }

  // ------------------------- 原生 REST + WS 生图与真中断 -------------------------

  /// 标记中止当前 ComfyUI 出图，并立即向服务端发送 `/interrupt` 与队列删除请求。
  void requestAbort() {
    _abortRequested = true;
    final completer = _abortCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    final promptId = _activePromptId;
    final service = _service;
    if (service != null) {
      unawaited(
        service.interrupt().catchError((Object error, StackTrace stackTrace) {
          DiagnosticLogger.logError(
            scope: 'ComfyUiController',
            operation: 'requestAbort.interrupt',
            error: error,
            stackTrace: stackTrace,
          );
        }),
      );
      if (promptId != null && promptId.isNotEmpty) {
        unawaited(
          service.deleteFromQueue([promptId]).catchError((
            Object error,
            StackTrace stackTrace,
          ) {
            DiagnosticLogger.logError(
              scope: 'ComfyUiController',
              operation: 'requestAbort.deleteFromQueue',
              error: error,
              stackTrace: stackTrace,
            );
          }),
        );
      }
    }
  }

  void _clearExecutionHighlights() {
    _activePromptId = null;
    _executingNodeId = null;
    _cachedNodeIds = const {};
    _errorNodeId = null;
    _errorNodeMessage = null;
    _executingNodeStep = 0;
    _executingNodeMaxSteps = 0;
  }

  /// ComfyUI 原生模式生图主流程：编译 API 图 → 建 WebSocket → POST `/prompt` →
  /// 实时消费步数/预览/节点状态 → 按 `prompt_id` 拉取全部分辨率成品并入库。
  Future<void> generateImage() async {
    await ensureWorkflowStoreLoaded();
    if (!isAlive) return;

    final workflow = activeWorkflow;
    if (workflow == null) {
      _host.reportError(_host.l10n.vmComfyNoWorkflow);
      return;
    }

    if (workflow.bindings.positivePrompt != null &&
        _host.params.prompt.trim().isEmpty) {
      _host.reportError(_host.l10n.vmGenEmptyPrompt);
      return;
    }

    final wasViewingLatest = _host.isViewingLatest;
    _abortRequested = false;
    _abortCompleter = Completer<void>();
    _clearExecutionHighlights();
    _host.setGenerating(true, followPreview: wasViewingLatest);
    _host.clearErrorMessage();
    _host.setStatusMessage(_host.l10n.vmComfyPushing);
    notifyListeners();

    ComfyUiWebSocketSession? wsSession;
    try {
      final service = _ensureService();

      if (_host.params.seedTiming == NaiSeedTiming.before) {
        _host.applySeedMutationBefore();
      }
      var seed = _host.params.seed;
      if (seed < 0) {
        seed = generateRandomSeed();
        _host.replaceParamsQuietly(_host.params.copyWith(seed: seed));
      }

      final requestParams = _host.params;
      final cfg = _host.config;
      final compiledGraph = ComfyUiWorkflowGraph.compileForExecution(
        preset: workflow,
        input: ComfyUiCompileInput(
          positivePrompt: requestParams.finalPrompt,
          negativePrompt: requestParams.negativePrompt.trim(),
          width: requestParams.width,
          height: requestParams.height,
          steps: requestParams.effectiveSteps,
          cfg: requestParams.scale,
          seed: seed,
          samplerName: cfg.comfyUiSampler.trim(),
          scheduler: cfg.comfyUiScheduler.trim(),
        ),
      );

      final clientId = _generateId('st');
      // 优先在 POST /prompt 前建立 WebSocket，确保不漏掉首帧事件；握手失败则降级轮询 /history
      try {
        wsSession = await service.connectWebSocket(clientId);
      } on ComfyUiException catch (error, stackTrace) {
        DiagnosticLogger.logError(
          scope: 'ComfyUiController',
          operation: 'connectWebSocket.fallbackToPolling',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!isAlive || _abortRequested) {
        _host.setStatusMessage(_host.l10n.vmGenAborted);
        return;
      }

      final ComfyUiQueuedPrompt queued;
      try {
        queued = await service.queuePrompt(
          prompt: compiledGraph,
          clientId: clientId,
        );
      } on ComfyUiException catch (e) {
        if (!isAlive) return;
        if (e.isConnectionError) {
          _status = ComfyUiConnectionStatus.disconnected;
          _lastError = e.message;
          _host.reportError(
            _host.l10n.vmComfyUnreachable(e.message),
            notify: false,
          );
        } else {
          _host.reportError(_host.l10n.vmComfyFailed(e.message), notify: false);
        }
        return;
      }
      if (!isAlive) return;

      _status = ComfyUiConnectionStatus.connected;
      _lastError = null;
      _activePromptId = queued.promptId;
      _host.liveProgressController.begin(
        requestParams.effectiveSteps,
        DateTime.now(),
      );
      _host.setStatusMessage(_host.l10n.vmComfyQueued);
      notifyListeners();

      final collectedFromWs = <ComfyUiOutputImageRef>[];
      final completed = await _awaitPromptCompletion(
        service: service,
        wsSession: wsSession,
        promptId: queued.promptId,
        workflow: workflow,
        collectedFromWs: collectedFromWs,
      );
      if (!isAlive) return;
      if (_abortRequested) {
        _host.setStatusMessage(_host.l10n.vmGenAborted);
        return;
      }
      if (!completed) {
        _host.reportError(_host.l10n.vmComfyWaitTimeout, notify: false);
        return;
      }

      // 从 /history/{prompt_id} 精准拉取全部输出图引用（支持多张 Batch），缺失时回退 WS 收集项
      final outputRefs = await _resolveOutputImages(
        service: service,
        promptId: queued.promptId,
        wsCollected: collectedFromWs,
      );
      if (!isAlive) return;
      if (outputRefs.isEmpty) {
        _host.reportError(_host.l10n.vmComfyNoOutputImages, notify: false);
        return;
      }

      _host.liveProgressController.complete();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < outputRefs.length; i++) {
        if (!isAlive || _abortRequested) return;
        final bytes = await service.fetchViewImageBytes(outputRefs[i]);
        if (!isAlive || _abortRequested) return;
        final image = await _repository.recordComfyUiImage(
          id: outputRefs.length == 1 ? 'comfy_$nowMs' : 'comfy_${nowMs}_$i',
          bytes: bytes,
          params: requestParams,
          seed: seed,
          persistence: cfg.imagePersistenceOptions,
        );
        if (!isAlive) return;
        _host.applyGeneratedImage(
          image,
          wasViewingLatest: _host.isViewingGeneratingPreview,
        );
      }
      if (_host.params.seedTiming == NaiSeedTiming.after) {
        _host.applySeedMutationAfter(seed);
      }
    } on ComfyUiException catch (e) {
      if (isAlive) {
        _host.reportError(_host.l10n.vmComfyFailed(e.message), notify: false);
        _host.setStatusMessage(null);
      }
    } catch (e, st) {
      DiagnosticLogger.logError(
        scope: 'ComfyUiController',
        operation: 'generateImage',
        error: e,
        stackTrace: st,
      );
      if (isAlive) {
        _host.reportError(_host.l10n.vmComfyFailed('$e'), notify: false);
        _host.setStatusMessage(null);
      }
    } finally {
      await wsSession?.close();
      _abortRequested = false;
      _abortCompleter = null;
      _activePromptId = null;
      _executingNodeId = null;
      _executingNodeStep = 0;
      _executingNodeMaxSteps = 0;
      _host.setGenerating(false);
      if (isAlive) {
        _host.liveProgressController.clear();
        notifyListeners();
      }
    }
  }

  /// 通过 WebSocket 事件流等待 [promptId] 完成；若 WS 不可用或中途断开则自动回退轮询 `/history/{prompt_id}`。
  Future<bool> _awaitPromptCompletion({
    required ComfyUiService service,
    required ComfyUiWebSocketSession? wsSession,
    required String promptId,
    required ComfyUiWorkflowPreset workflow,
    required List<ComfyUiOutputImageRef> collectedFromWs,
  }) async {
    final deadline = DateTime.now().add(_waitTimeout);

    if (wsSession != null) {
      final done = Completer<bool>();
      Uint8List? latestPreview;
      var lastStep = 0;
      var lastMax = _host.params.effectiveSteps;
      var wsClosedEarly = false;

      void finish(bool value) {
        if (!done.isCompleted) done.complete(value);
      }

      void fail(Object error) {
        if (!done.isCompleted) done.completeError(error);
      }

      final sub = wsSession.events.listen(
        (event) {
          if (!isAlive || _abortRequested) {
            finish(false);
            return;
          }
          switch (event) {
            case ComfyUiExecutionCachedEvent():
              if (event.promptId == promptId) {
                _cachedNodeIds = {..._cachedNodeIds, ...event.nodes};
                notifyListeners();
              }
            case ComfyUiNodeExecutingEvent():
              if (event.promptId != null && event.promptId != promptId) return;
              if (event.isCompleted) {
                _executingNodeId = null;
                notifyListeners();
                finish(true);
              } else {
                _executingNodeId = event.nodeId;
                _executingNodeStep = 0;
                _executingNodeMaxSteps = 0;
                final label = _nodeDisplayLabel(workflow, event.nodeId!);
                _host.setStatusMessage(_host.l10n.vmComfyExecutingNode(label));
                notifyListeners();
              }
            case ComfyUiNodeProgressEvent():
              if (event.promptId != null && event.promptId != promptId) return;
              lastStep = event.value;
              lastMax = event.max > 0 ? event.max : lastMax;
              _executingNodeStep = lastStep;
              _executingNodeMaxSteps = lastMax;
              if (event.nodeId != null) {
                _executingNodeId = event.nodeId;
              }
              _host.liveProgressController.updateFrame(
                previewBytes: latestPreview,
                currentStep: lastStep,
                totalSteps: lastMax,
              );
              notifyListeners();
            case ComfyUiPreviewImageEvent():
              latestPreview = event.imageBytes;
              _host.liveProgressController.updateFrame(
                previewBytes: latestPreview,
                currentStep: lastStep,
                totalSteps: lastMax,
              );
            case ComfyUiNodeExecutedEvent():
              if (event.promptId == promptId && event.images.isNotEmpty) {
                collectedFromWs.addAll(event.images);
              }
            case ComfyUiExecutionErrorEvent():
              if (event.promptId == promptId) {
                _errorNodeId = event.nodeId;
                _errorNodeMessage = event.message;
                notifyListeners();
                final prefix = event.nodeType != null
                    ? '${event.nodeType}: '
                    : '';
                fail(ComfyUiException('$prefix${event.message}'));
              }
            case ComfyUiExecutionInterruptedEvent():
              if (event.promptId == null || event.promptId == promptId) {
                _abortRequested = true;
                finish(false);
              }
            case ComfyUiExecutionStartEvent():
            case ComfyUiStatusEvent():
              break;
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          wsClosedEarly = true;
          finish(false);
        },
        onDone: () {
          wsClosedEarly = true;
          finish(false);
        },
      );

      final abortFuture = _abortCompleter?.future.then((_) => false);
      final remaining = deadline.difference(DateTime.now());
      try {
        final futures = <Future<bool>>[done.future, ?abortFuture];
        final result = await Future.any(futures).timeout(
          remaining.isNegative ? Duration.zero : remaining,
          onTimeout: () => false,
        );
        if (result || _abortRequested || !isAlive) {
          return result;
        }
        if (!wsClosedEarly) {
          return false;
        }
      } finally {
        await sub.cancel();
      }
    }

    // WS 不可用或中途断开时回退轮询 /history/{prompt_id}
    while (DateTime.now().isBefore(deadline)) {
      if (!isAlive || _abortRequested) return false;
      final item = await service.fetchHistoryItem(promptId);
      if (!isAlive || _abortRequested) return false;
      if (item != null) {
        final status = asStringMap(item['status']);
        final statusStr = status?['status_str'] as String?;
        if (statusStr == 'error') {
          throw const ComfyUiException('ComfyUI 服务端执行报错，请检查控制台日志');
        }
        final outputs = asStringMap(item['outputs']);
        if ((outputs != null && outputs.isNotEmpty) ||
            status?['completed'] == true) {
          return true;
        }
      }
      await Future<void>.delayed(_historyPollInterval);
    }
    return false;
  }

  Future<List<ComfyUiOutputImageRef>> _resolveOutputImages({
    required ComfyUiService service,
    required String promptId,
    required List<ComfyUiOutputImageRef> wsCollected,
  }) async {
    // 刚收到 executing(null) 时 /history 可能有数十毫秒延迟，短重试 3 次
    for (var attempt = 0; attempt < 3; attempt++) {
      final historyItem = await service.fetchHistoryItem(promptId);
      final outputs = asStringMap(historyItem?['outputs']);
      if (outputs != null && outputs.isNotEmpty) {
        final extracted = ComfyUiWorkflowGraph.extractOutputImagesFromOutputs(
          outputs,
        );
        if (extracted.isNotEmpty) return extracted;
      }
      if (wsCollected.isNotEmpty) return wsCollected;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return wsCollected;
  }

  String _nodeDisplayLabel(ComfyUiWorkflowPreset workflow, String nodeId) {
    final title = workflow.nodeLayouts[nodeId]?.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    final cls = workflow.apiGraph[nodeId]?['class_type'] as String?;
    if (cls != null && cls.isNotEmpty) return cls;
    return '#$nodeId';
  }

  static String? _fileStem(String? fileName) {
    if (fileName == null || fileName.trim().isEmpty) return null;
    final base = fileName.trim().split(RegExp(r'[/\\]')).last;
    final dot = base.lastIndexOf('.');
    final stem = dot > 0 ? base.substring(0, dot) : base;
    return stem.isEmpty ? null : stem;
  }

  static String _generateId(String prefix) {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rand = _random.nextInt(0xFFFF).toRadixString(36).padLeft(4, '0');
    return '${prefix}_${ts}_$rand';
  }

  @override
  void dispose() {
    markDisposed();
    _canvasMode?.removeListener(_onCanvasModeChanged);
    _statusGuard.invalidate();
    _optionsGuard.invalidate();
    _service?.close();
    _service = null;
    super.dispose();
  }
}
