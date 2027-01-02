/// ComfyUI 工作流图引擎：解析、拓扑槽位识别、模型组件扫描、自动布局与动态 LoRA 注入编译。
///
/// 全程纯 Dart、零第三方自定义节点依赖：
/// - 支持从 `GET /history` 捕获最近一次运行的 API 图与 `extra_pnginfo.workflow` 原始布局；
/// - 支持从 ComfyUI 导出的 PNG (`prompt` / `workflow` 元数据块) 或 API JSON 直接构建模板；
/// - 按图连线拓扑自动识别正负向提示词、分辨率、采样器/步数/CFG/种子/调度器与主模型/CLIP 源；
/// - 提交前无损深拷贝并在主模型输出链路动态注入原生 `LoraLoader` / `LoraLoaderModelOnly` 链。
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:novelai_harness/core/diagnostics/diagnostic_logger.dart';
import 'package:novelai_harness/core/utils/json_read_helpers.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/data/services/image_metadata_service.dart';

/// 工作流节点间的有向数据边（供画布连线渲染与拓扑分析复用）
class ComfyUiGraphEdge {
  final String fromNodeId;
  final int fromOutputIndex;
  final String toNodeId;
  final String toInputField;

  const ComfyUiGraphEdge({
    required this.fromNodeId,
    required this.fromOutputIndex,
    required this.toNodeId,
    required this.toInputField,
  });
}

/// 提交到 `POST /prompt` 前的运行时工作台参数覆写包
class ComfyUiCompileInput {
  final String positivePrompt;
  final String negativePrompt;
  final int width;
  final int height;
  final int steps;
  final double cfg;
  final int seed;

  /// 为空表示跟随工作流默认采样器
  final String samplerName;

  /// 为空表示跟随工作流默认调度器
  final String scheduler;

  const ComfyUiCompileInput({
    required this.positivePrompt,
    required this.negativePrompt,
    required this.width,
    required this.height,
    required this.steps,
    required this.cfg,
    required this.seed,
    this.samplerName = '',
    this.scheduler = '',
  });
}

/// ComfyUI 工作流图解析、分析与编译静态工具类
class ComfyUiWorkflowGraph {
  const ComfyUiWorkflowGraph._();

  static const Set<String> _samplerClasses = {
    'KSampler',
    'KSamplerAdvanced',
    'SamplerCustom',
    'SamplerCustomAdvanced',
    'KSampler (Efficient)',
    'KSampler Adv. (Efficient)',
  };

  static const Set<String> _promptTextFields = {
    'text',
    'clip_l',
    't5xxl',
    'prompt',
    'positive',
    'string',
    'value',
  };

  static const Set<String> _modelLoaderClasses = {
    'CheckpointLoaderSimple',
    'CheckpointLoader',
    'ImageOnlyCheckpointLoader',
    'UNETLoader',
    'UnetLoaderGGUF',
    'DiffusionModelLoader',
    'NunchakuFluxDiTLoader',
    'NunchakuQwenImageDiTLoader',
    'LoadDiffusionModel',
  };

  static const Set<String> _clipLoaderClasses = {
    'CLIPLoader',
    'DualCLIPLoader',
    'TripleCLIPLoader',
    'QuadrupleCLIPLoader',
    'CLIPLoaderGGUF',
    'DualCLIPLoaderGGUF',
    'TripleCLIPLoaderGGUF',
  };

  // ------------------------- 捕获与导入解析 -------------------------

  /// 从 `GET /history` 单条记录中提取工作流模板（同时还原 API 图与原画布坐标）。
  ///
  /// ComfyUI `/history` 单条记录结构：
  /// `prompt`: `[number, prompt_id, apiGraph, extraData, outputsToExecute]`
  static ComfyUiWorkflowPreset extractPresetFromHistoryItem(
    Map<Object?, Object?> historyItem, {
    required String id,
    String? name,
    DateTime? now,
  }) {
    final promptTuple = historyItem['prompt'];
    if (promptTuple is! List<Object?> || promptTuple.length < 3) {
      throw const ComfyUiException('历史记录中缺少可执行的工作流节点图');
    }
    final apiGraph = normalizeApiGraph(promptTuple[2]);
    if (apiGraph == null || apiGraph.isEmpty) {
      throw const ComfyUiException('历史记录中的工作流节点图为空或格式不受支持');
    }

    Map<String, ComfyUiNodeLayout> rawLayouts = const {};
    if (promptTuple.length >= 4) {
      final extraData = asStringMap(promptTuple[3]);
      final extraPngInfo = asStringMap(extraData?['extra_pnginfo']);
      final workflowMap = asStringMap(extraPngInfo?['workflow']);
      if (workflowMap != null) {
        rawLayouts = extractLayoutsFromUiWorkflow(workflowMap);
      }
    }

    final timestamp = now ?? DateTime.now();
    final layouts = ensureCompleteLayouts(apiGraph, rawLayouts);
    final bindings = detectBindings(apiGraph);
    final resolvedName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : inferWorkflowName(apiGraph, layouts);

    return ComfyUiWorkflowPreset(
      id: id,
      name: resolvedName,
      apiGraph: apiGraph,
      nodeLayouts: layouts,
      bindings: bindings,
      createdAt: timestamp,
      updatedAt: timestamp,
    );
  }

  /// 从 PNG 字节（ComfyUI 生成图）或 API JSON 字节提取工作流模板。
  static ComfyUiWorkflowPreset extractPresetFromBytes(
    Uint8List bytes, {
    required String id,
    String? fallbackName,
    DateTime? now,
  }) {
    if (ImageMetadataService.isPngHeader(bytes)) {
      final textChunks = ImageMetadataService.extractPngTextData(bytes);
      final promptRaw = textChunks['prompt'];
      if (promptRaw == null || promptRaw.trim().isEmpty) {
        throw const ComfyUiException(
          '该 PNG 图片中未包含 ComfyUI API 工作流 (prompt) 元数据',
        );
      }
      Map<String, ComfyUiNodeLayout> rawLayouts = const {};
      final workflowRaw = textChunks['workflow'];
      if (workflowRaw != null && workflowRaw.trim().isNotEmpty) {
        try {
          final decodedWorkflow = asStringMap(jsonDecode(workflowRaw));
          if (decodedWorkflow != null) {
            rawLayouts = extractLayoutsFromUiWorkflow(decodedWorkflow);
          }
        } on FormatException catch (error, stackTrace) {
          DiagnosticLogger.logError(
            scope: 'ComfyUiWorkflowGraph',
            operation: 'extractPresetFromBytes.parseWorkflowLayout',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      return extractPresetFromApiJsonString(
        promptRaw,
        id: id,
        fallbackName: fallbackName,
        rawLayouts: rawLayouts,
        now: now,
      );
    }

    final text = utf8.decode(bytes, allowMalformed: true);
    return extractPresetFromApiJsonString(
      text,
      id: id,
      fallbackName: fallbackName,
      now: now,
    );
  }

  /// 从 API 格式 JSON 字符串构建工作流模板。
  static ComfyUiWorkflowPreset extractPresetFromApiJsonString(
    String jsonText, {
    required String id,
    String? fallbackName,
    Map<String, ComfyUiNodeLayout> rawLayouts = const {},
    DateTime? now,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException {
      throw const ComfyUiException('文件内容不是有效的 JSON');
    }

    final rootMap = asStringMap(decoded);
    if (rootMap == null) {
      throw const ComfyUiException('工作流 JSON 根节点必须是对象');
    }

    // 兼容包裹了 {"prompt": {...}, "workflow": {...}} 的复合导出格式
    var candidateGraph = rootMap;
    var mergedLayouts = rawLayouts;
    if (rootMap.containsKey('prompt') &&
        asStringMap(rootMap['prompt']) != null) {
      candidateGraph = asStringMap(rootMap['prompt'])!;
      final embeddedWorkflow = asStringMap(rootMap['workflow']);
      if (embeddedWorkflow != null && mergedLayouts.isEmpty) {
        mergedLayouts = extractLayoutsFromUiWorkflow(embeddedWorkflow);
      }
    }

    final apiGraph = normalizeApiGraph(candidateGraph);
    if (apiGraph == null || apiGraph.isEmpty) {
      if (rootMap['nodes'] is List<Object?> &&
          rootMap['links'] is List<Object?>) {
        throw const ComfyUiException(
          '这是 ComfyUI 编辑器格式 JSON，无法直接执行；请导出 API 格式 (Export API)，或在 ComfyUI 中运行一次后点「捕获最近工作流」，也可直接导入 ComfyUI 生成的 PNG 图片',
        );
      }
      throw const ComfyUiException(
        '未在 JSON 中找到有效的 ComfyUI API 节点定义 (class_type)',
      );
    }

    final timestamp = now ?? DateTime.now();
    final layouts = ensureCompleteLayouts(apiGraph, mergedLayouts);
    final bindings = detectBindings(apiGraph);
    final resolvedName =
        (fallbackName != null && fallbackName.trim().isNotEmpty)
        ? fallbackName.trim()
        : inferWorkflowName(apiGraph, layouts);

    return ComfyUiWorkflowPreset(
      id: id,
      name: resolvedName,
      apiGraph: apiGraph,
      nodeLayouts: layouts,
      bindings: bindings,
      createdAt: timestamp,
      updatedAt: timestamp,
    );
  }

  /// 规范化校验 ComfyUI API 节点图（仅保留合法的 `{class_type, inputs}` 节点）。
  static Map<String, Map<String, dynamic>>? normalizeApiGraph(Object? raw) {
    final map = asStringMap(raw);
    if (map == null) return null;
    final result = <String, Map<String, dynamic>>{};
    for (final entry in map.entries) {
      final node = asStringMap(entry.value);
      if (node == null) continue;
      final classType = node['class_type'];
      if (classType is! String || classType.trim().isEmpty) continue;
      final inputs = asStringMap(node['inputs']) ?? <String, dynamic>{};
      final meta = asStringMap(node['_meta']);
      result[entry.key] = {
        'class_type': classType,
        'inputs': _deepCopyMap(inputs),
        if (meta != null) '_meta': _deepCopyMap(meta),
      };
    }
    return result.isEmpty ? null : result;
  }

  /// 从 LiteGraph UI `workflow` JSON 中提取每个节点的坐标、尺寸、标题与配色。
  static Map<String, ComfyUiNodeLayout> extractLayoutsFromUiWorkflow(
    Map<Object?, Object?> workflowJson,
  ) {
    final nodes = workflowJson['nodes'];
    if (nodes is! List<Object?>) return const {};
    final result = <String, ComfyUiNodeLayout>{};
    for (final item in nodes) {
      final node = asStringMap(item);
      if (node == null) continue;
      final rawId = node['id'];
      if (rawId == null) continue;
      final nodeId = rawId.toString();
      final (x, y) = _readPair(node['pos'], 0.0, 0.0);
      final (w, h) = _readPair(node['size'], 240.0, 140.0);
      result[nodeId] = ComfyUiNodeLayout(
        nodeId: nodeId,
        x: x,
        y: y,
        width: w.clamp(160.0, 480.0),
        height: h.clamp(80.0, 420.0),
        title: node['title'] as String?,
        color: node['color'] as String?,
        bgColor: node['bgcolor'] as String?,
      );
    }
    return result;
  }

  static (double, double) _readPair(
    Object? raw,
    double fallbackA,
    double fallbackB,
  ) {
    if (raw is List<Object?> && raw.length >= 2) {
      return (
        coerceJsonDouble(raw[0], fallbackA),
        coerceJsonDouble(raw[1], fallbackB),
      );
    }
    final map = asStringMap(raw);
    if (map != null) {
      return (
        readJsonDouble(map, '0', fallbackA),
        readJsonDouble(map, '1', fallbackB),
      );
    }
    return (fallbackA, fallbackB);
  }

  /// 根据主底模/UNET 文件名或节点数推断可读的工作流名称。
  static String inferWorkflowName(
    Map<String, Map<String, dynamic>> apiGraph,
    Map<String, ComfyUiNodeLayout> layouts,
  ) {
    final components = detectModelComponents(apiGraph, layouts);
    for (final kind in const [
      ComfyUiModelComponentKind.checkpoint,
      ComfyUiModelComponentKind.unet,
    ]) {
      for (final slot in components) {
        if (slot.kind == kind && slot.defaultValue.trim().isNotEmpty) {
          final file = slot.defaultValue.split(RegExp(r'[/\\]')).last;
          final dot = file.lastIndexOf('.');
          final stem = dot > 0 ? file.substring(0, dot) : file;
          if (stem.isNotEmpty) return stem;
        }
      }
    }
    return 'ComfyUI Workflow (${apiGraph.length})';
  }

  // ------------------------- 拓扑槽位自动识别 -------------------------

  /// 沿有向图拓扑自动识别工作流的核心参数槽位与主模型/CLIP 源节点。
  static ComfyUiWorkflowBindings detectBindings(
    Map<String, Map<String, dynamic>> apiGraph,
  ) {
    if (apiGraph.isEmpty) return ComfyUiWorkflowBindings.empty;

    final primarySamplerId = _findPrimarySamplerNodeId(apiGraph);
    ComfyUiSlotRef? stepsSlot;
    ComfyUiSlotRef? cfgSlot;
    ComfyUiSlotRef? seedSlot;
    ComfyUiSlotRef? samplerNameSlot;
    ComfyUiSlotRef? schedulerSlot;
    ComfyUiSlotRef? denoiseSlot;
    ComfyUiSlotRef? positivePrompt;
    ComfyUiSlotRef? negativePrompt;
    String? resolutionNodeId;
    String? modelSourceNodeId;
    var modelSourceOutputIndex = 0;
    String? clipSourceNodeId;
    int? clipSourceOutputIndex;

    if (primarySamplerId != null) {
      final samplerInputs = _inputsOf(apiGraph, primarySamplerId);

      // 1. 采样参数：优先本节点直接字段，其次回溯 SamplerCustomAdvanced 的模块化上游节点
      stepsSlot =
          _directScalarSlot(apiGraph, primarySamplerId, const ['steps']) ??
          _traceScalarSlotFromInput(
            apiGraph,
            primarySamplerId,
            const ['sigmas', 'scheduler'],
            const ['steps'],
          );
      schedulerSlot =
          _directScalarSlot(apiGraph, primarySamplerId, const ['scheduler']) ??
          _traceScalarSlotFromInput(
            apiGraph,
            primarySamplerId,
            const ['sigmas'],
            const ['scheduler'],
          );
      samplerNameSlot =
          _directScalarSlot(apiGraph, primarySamplerId, const [
            'sampler_name',
          ]) ??
          _traceScalarSlotFromInput(
            apiGraph,
            primarySamplerId,
            const ['sampler'],
            const ['sampler_name'],
          );
      seedSlot =
          _directScalarSlot(apiGraph, primarySamplerId, const [
            'seed',
            'noise_seed',
          ]) ??
          _traceScalarSlotFromInput(
            apiGraph,
            primarySamplerId,
            const ['noise'],
            const ['noise_seed', 'seed'],
          );
      cfgSlot =
          _directScalarSlot(apiGraph, primarySamplerId, const ['cfg']) ??
          _traceScalarSlotFromInput(
            apiGraph,
            primarySamplerId,
            const ['guider'],
            const ['cfg', 'guidance'],
          );
      denoiseSlot =
          _directScalarSlot(apiGraph, primarySamplerId, const ['denoise']) ??
          _traceScalarSlotFromInput(
            apiGraph,
            primarySamplerId,
            const ['sigmas'],
            const ['denoise'],
          );

      // 2. 正负向提示词：支持 KSampler 直接连线，也支持 SamplerCustomAdvanced -> guider -> positive/negative
      final conditioningHostId =
          _resolveGuiderNodeId(apiGraph, primarySamplerId) ?? primarySamplerId;
      final condInputs = _inputsOf(apiGraph, conditioningHostId);

      final posLink =
          parseNodeLink(condInputs['positive']) ??
          parseNodeLink(condInputs['conditioning']);
      if (posLink != null) {
        positivePrompt = _tracePromptSlot(apiGraph, posLink.$1);
      }

      final negLink = parseNodeLink(condInputs['negative']);
      if (negLink != null) {
        final traced = _tracePromptSlot(apiGraph, negLink.$1);
        if (traced != null && traced != positivePrompt) {
          negativePrompt = traced;
        }
      }

      // 3. 若 cfg 尚未识别（如 Flux BasicGuider + FluxGuidance），沿正向链路寻找 FluxGuidance.guidance
      if (cfgSlot == null && posLink != null) {
        cfgSlot = _traceGuidanceSlot(apiGraph, posLink.$1);
      }

      // 4. 分辨率：从 latent_image / latent 向上游回溯找到具 width+height 整数输入的节点
      final latentLink =
          parseNodeLink(samplerInputs['latent_image']) ??
          parseNodeLink(samplerInputs['latent']);
      if (latentLink != null) {
        resolutionNodeId = _traceResolutionNodeId(apiGraph, latentLink.$1);
      }

      // 5. 主模型源节点：从采样器或 guider 的 model 边向上游回溯到最底层的底模/UNET 加载器
      final modelStart =
          parseNodeLink(samplerInputs['model']) ??
          parseNodeLink(condInputs['model']);
      if (modelStart != null) {
        final source = _traceBaseModelSource(
          apiGraph,
          modelStart.$1,
          modelStart.$2,
        );
        modelSourceNodeId = source.$1;
        modelSourceOutputIndex = source.$2;
      }
    }

    // 兜底：若链路未命中提示词或分辨率，再在全图按常见节点类启发式查找
    positivePrompt ??= _fallbackPromptSlots(apiGraph).$1;
    negativePrompt ??= _fallbackPromptSlots(
      apiGraph,
      excludeNodeId: positivePrompt?.nodeId,
    ).$2;
    resolutionNodeId ??= _fallbackResolutionNodeId(apiGraph);

    // 6. 主 CLIP/TE 源节点：优先从正向提示词节点的 clip 边向上游回溯到底层加载器
    if (positivePrompt != null) {
      final promptInputs = _inputsOf(apiGraph, positivePrompt.nodeId);
      final clipLink = parseNodeLink(promptInputs['clip']);
      if (clipLink != null) {
        final source = _traceBaseClipSource(apiGraph, clipLink.$1, clipLink.$2);
        clipSourceNodeId = source.$1;
        clipSourceOutputIndex = source.$2;
      }
    }
    // 若模型源是 CheckpointLoader* 且尚未找到 CLIP 源，默认输出端口 1 即 CLIP
    if (clipSourceNodeId == null && modelSourceNodeId != null) {
      final modelClass = _classTypeOf(apiGraph, modelSourceNodeId);
      if (modelClass.contains('CheckpointLoader')) {
        clipSourceNodeId = modelSourceNodeId;
        clipSourceOutputIndex = 1;
      }
    }
    // 兜底扫描 CLIP 加载器
    if (clipSourceNodeId == null) {
      for (final entry in apiGraph.entries) {
        final cls = _classTypeOf(apiGraph, entry.key);
        if (_clipLoaderClasses.contains(cls) ||
            cls.contains('CLIPLoader') ||
            cls.contains('ClipLoader')) {
          clipSourceNodeId = entry.key;
          clipSourceOutputIndex = 0;
          break;
        }
      }
    }
    // 兜底扫描模型加载器
    if (modelSourceNodeId == null) {
      for (final entry in apiGraph.entries) {
        final cls = _classTypeOf(apiGraph, entry.key);
        if (_modelLoaderClasses.contains(cls) ||
            cls.contains('CheckpointLoader') ||
            cls.contains('UNETLoader')) {
          modelSourceNodeId = entry.key;
          modelSourceOutputIndex = 0;
          break;
        }
      }
    }

    return ComfyUiWorkflowBindings(
      positivePrompt: positivePrompt,
      negativePrompt: negativePrompt,
      resolutionNodeId: resolutionNodeId,
      samplerNodeId: primarySamplerId,
      stepsSlot: stepsSlot,
      cfgSlot: cfgSlot,
      seedSlot: seedSlot,
      samplerNameSlot: samplerNameSlot,
      schedulerSlot: schedulerSlot,
      denoiseSlot: denoiseSlot,
      modelSourceNodeId: modelSourceNodeId,
      modelSourceOutputIndex: modelSourceOutputIndex,
      clipSourceNodeId: clipSourceNodeId,
      clipSourceOutputIndex: clipSourceOutputIndex,
    );
  }

  /// 扫描工作流中的全部模型组件加载器（Checkpoint / UNET / CLIP(TE) / VAE）。
  static List<ComfyUiModelComponentSlot> detectModelComponents(
    Map<String, Map<String, dynamic>> apiGraph, [
    Map<String, ComfyUiNodeLayout> layouts = const {},
  ]) {
    final slots = <ComfyUiModelComponentSlot>[];

    for (final entry in apiGraph.entries) {
      final nodeId = entry.key;
      final classType = _classTypeOf(apiGraph, nodeId);
      final inputs = _inputsOf(apiGraph, nodeId);
      final metaTitle = _titleOf(apiGraph, nodeId, layouts);

      void addField(
        String field,
        ComfyUiModelComponentKind kind,
        String fallbackLabel,
      ) {
        final raw = inputs[field];
        if (raw is! String) return; // 被连线覆盖的字段不作为静态下拉
        slots.add(
          ComfyUiModelComponentSlot(
            nodeId: nodeId,
            classType: classType,
            field: field,
            kind: kind,
            label: metaTitle != null && metaTitle != classType
                ? '$metaTitle · $fallbackLabel'
                : fallbackLabel,
            defaultValue: raw,
          ),
        );
      }

      if (classType.contains('CheckpointLoader') ||
          inputs.containsKey('ckpt_name')) {
        addField(
          'ckpt_name',
          ComfyUiModelComponentKind.checkpoint,
          'Checkpoint',
        );
      }
      if (classType.contains('UNETLoader') ||
          classType.contains('UnetLoader') ||
          classType.contains('DiffusionModelLoader') ||
          classType.contains('DiTLoader') ||
          inputs.containsKey('unet_name')) {
        if (inputs.containsKey('unet_name')) {
          addField('unet_name', ComfyUiModelComponentKind.unet, 'UNET');
        } else if (inputs.containsKey('model_name')) {
          addField('model_name', ComfyUiModelComponentKind.unet, 'UNET');
        }
      }
      if (classType.contains('CLIPLoader') ||
          classType.contains('ClipLoader') ||
          inputs.containsKey('clip_name') ||
          inputs.containsKey('clip_name1')) {
        addField('clip_name', ComfyUiModelComponentKind.clip, 'Text Encoder');
        addField(
          'clip_name1',
          ComfyUiModelComponentKind.clip,
          'Text Encoder 1',
        );
        addField(
          'clip_name2',
          ComfyUiModelComponentKind.clip,
          'Text Encoder 2',
        );
        addField(
          'clip_name3',
          ComfyUiModelComponentKind.clip,
          'Text Encoder 3',
        );
        addField(
          'clip_name4',
          ComfyUiModelComponentKind.clip,
          'Text Encoder 4',
        );
      }
      if (classType.contains('VAELoader') || inputs.containsKey('vae_name')) {
        addField('vae_name', ComfyUiModelComponentKind.vae, 'VAE');
      }
    }

    slots.sort((a, b) {
      final kindCmp = a.kind.index.compareTo(b.kind.index);
      if (kindCmp != 0) return kindCmp;
      final idCmp = _compareNodeIds(a.nodeId, b.nodeId);
      if (idCmp != 0) return idCmp;
      return a.field.compareTo(b.field);
    });
    return slots;
  }

  /// 提取工作流图的全部有向边（供画布连线绘制与拓扑排布使用）。
  static List<ComfyUiGraphEdge> extractEdges(
    Map<String, Map<String, dynamic>> apiGraph,
  ) {
    final edges = <ComfyUiGraphEdge>[];
    for (final entry in apiGraph.entries) {
      final toNodeId = entry.key;
      final inputs = _inputsOf(apiGraph, toNodeId);
      for (final inputEntry in inputs.entries) {
        final link = parseNodeLink(inputEntry.value);
        if (link == null) continue;
        if (!apiGraph.containsKey(link.$1)) continue;
        edges.add(
          ComfyUiGraphEdge(
            fromNodeId: link.$1,
            fromOutputIndex: link.$2,
            toNodeId: toNodeId,
            toInputField: inputEntry.key,
          ),
        );
      }
    }
    return edges;
  }

  // ------------------------- 自动布局兜底 -------------------------

  /// 补全缺失的节点坐标：保留已有 LiteGraph 坐标，缺失节点按 DAG 拓扑分层排布。
  static Map<String, ComfyUiNodeLayout> ensureCompleteLayouts(
    Map<String, Map<String, dynamic>> apiGraph,
    Map<String, ComfyUiNodeLayout> existing,
  ) {
    if (apiGraph.isEmpty) return const {};

    final merged = <String, ComfyUiNodeLayout>{};
    var hasAllExisting = true;
    for (final nodeId in apiGraph.keys) {
      final found = existing[nodeId];
      if (found != null) {
        merged[nodeId] = found;
      } else {
        hasAllExisting = false;
      }
    }

    if (hasAllExisting && merged.isNotEmpty) {
      return _normalizeLayoutOrigin(merged);
    }

    // 计算拓扑层级（最长入边路径）
    final edges = extractEdges(apiGraph);
    final incoming = <String, List<String>>{
      for (final id in apiGraph.keys) id: <String>[],
    };
    final outgoing = <String, List<String>>{
      for (final id in apiGraph.keys) id: <String>[],
    };
    for (final e in edges) {
      incoming[e.toNodeId]!.add(e.fromNodeId);
      outgoing[e.fromNodeId]!.add(e.toNodeId);
    }

    final inDegree = <String, int>{
      for (final entry in incoming.entries) entry.key: entry.value.length,
    };
    final depth = <String, int>{for (final id in apiGraph.keys) id: 0};
    final queue = <String>[
      for (final entry in inDegree.entries)
        if (entry.value == 0) entry.key,
    ]..sort(_compareNodeIds);

    var head = 0;
    while (head < queue.length) {
      final u = queue[head++];
      final nextDepth = depth[u]! + 1;
      for (final v in outgoing[u]!) {
        if (nextDepth > depth[v]!) {
          depth[v] = nextDepth;
        }
        inDegree[v] = inDegree[v]! - 1;
        if (inDegree[v] == 0) {
          queue.add(v);
        }
      }
    }

    final columns = <int, List<String>>{};
    for (final id in apiGraph.keys) {
      columns.putIfAbsent(depth[id] ?? 0, () => <String>[]).add(id);
    }
    for (final col in columns.values) {
      col.sort(_compareNodeIds);
    }

    const colSpacing = 320.0;
    const rowGap = 36.0;
    const cardWidth = 250.0;
    final sortedCols = columns.keys.toList()..sort();

    for (final colIdx in sortedCols) {
      final ids = columns[colIdx]!;
      var y = 60.0;
      for (final id in ids) {
        if (!merged.containsKey(id)) {
          final inputsCount = _inputsOf(apiGraph, id).length;
          final estHeight = (88.0 + math.min(inputsCount, 8) * 20.0).clamp(
            100.0,
            260.0,
          );
          final meta = asStringMap(apiGraph[id]?['_meta']);
          merged[id] = ComfyUiNodeLayout(
            nodeId: id,
            x: 60.0 + colIdx * colSpacing,
            y: y,
            width: cardWidth,
            height: estHeight,
            title: meta?['title'] as String?,
          );
          y += estHeight + rowGap;
        }
      }
    }
    return _normalizeLayoutOrigin(merged);
  }

  static Map<String, ComfyUiNodeLayout> _normalizeLayoutOrigin(
    Map<String, ComfyUiNodeLayout> layouts,
  ) {
    if (layouts.isEmpty) return layouts;
    var minX = double.infinity;
    var minY = double.infinity;
    for (final l in layouts.values) {
      if (l.x < minX) minX = l.x;
      if (l.y < minY) minY = l.y;
    }
    const padding = 80.0;
    final dx = padding - minX;
    final dy = padding - minY;
    if (dx.abs() < 1.0 && dy.abs() < 1.0) return layouts;
    return {
      for (final entry in layouts.entries)
        entry.key: entry.value.copyWith(
          x: entry.value.x + dx,
          y: entry.value.y + dy,
        ),
    };
  }

  // ------------------------- 执行前图编译与动态 LoRA 注入 -------------------------

  /// 深拷贝模板 API 图，依次写入标量覆写、模型/TE/VAE 覆写、工作台参数与动态 LoRA 链。
  static Map<String, Map<String, dynamic>> compileForExecution({
    required ComfyUiWorkflowPreset preset,
    required ComfyUiCompileInput input,
  }) {
    final graph = <String, Map<String, dynamic>>{
      for (final entry in preset.apiGraph.entries)
        entry.key: _deepCopyMap(entry.value),
    };

    // 1. 画布内联标量参数覆写
    for (final entry in preset.scalarOverrides.entries) {
      final split = _splitCompositeKey(entry.key);
      if (split == null) continue;
      _setScalarInput(graph, split.$1, split.$2, entry.value);
    }

    // 2. 模型 / TE / VAE 组件覆写（空串 = 跟随工作流）
    for (final entry in preset.modelOverrides.entries) {
      final value = entry.value.trim();
      if (value.isEmpty) continue;
      final split = _splitCompositeKey(entry.key);
      if (split == null) continue;
      _setScalarInput(graph, split.$1, split.$2, value);
    }

    // 3. 工作台核心槽位覆写
    final b = preset.bindings;
    if (b.positivePrompt != null) {
      _setScalarInput(
        graph,
        b.positivePrompt!.nodeId,
        b.positivePrompt!.field,
        input.positivePrompt,
      );
    }
    if (b.negativePrompt != null) {
      _setScalarInput(
        graph,
        b.negativePrompt!.nodeId,
        b.negativePrompt!.field,
        input.negativePrompt,
      );
    }
    if (b.resolutionNodeId != null) {
      final resInputs = _inputsOf(graph, b.resolutionNodeId!);
      if (resInputs.containsKey('width') && resInputs['width'] is num) {
        resInputs['width'] = input.width;
      }
      if (resInputs.containsKey('height') && resInputs['height'] is num) {
        resInputs['height'] = input.height;
      }
    }
    if (b.stepsSlot != null) {
      _setScalarInput(
        graph,
        b.stepsSlot!.nodeId,
        b.stepsSlot!.field,
        input.steps,
      );
    }
    if (b.cfgSlot != null) {
      _setScalarInput(graph, b.cfgSlot!.nodeId, b.cfgSlot!.field, input.cfg);
    }
    if (b.seedSlot != null) {
      _setScalarInput(graph, b.seedSlot!.nodeId, b.seedSlot!.field, input.seed);
    }
    if (b.samplerNameSlot != null && input.samplerName.trim().isNotEmpty) {
      _setScalarInput(
        graph,
        b.samplerNameSlot!.nodeId,
        b.samplerNameSlot!.field,
        input.samplerName.trim(),
      );
    }
    if (b.schedulerSlot != null && input.scheduler.trim().isNotEmpty) {
      _setScalarInput(
        graph,
        b.schedulerSlot!.nodeId,
        b.schedulerSlot!.field,
        input.scheduler.trim(),
      );
    }

    // 4. 动态 LoRA 链注入（零自定义节点，使用 ComfyUI 内置 LoraLoader / LoraLoaderModelOnly）
    final activeLoras = preset.loras
        .where((l) => l.enabled && l.name.trim().isNotEmpty)
        .toList(growable: false);
    if (activeLoras.isNotEmpty && b.supportsDynamicLora) {
      _injectDynamicLoraChain(graph: graph, bindings: b, loras: activeLoras);
    }

    return graph;
  }

  /// 在主模型源节点（及可选 CLIP 源节点）出口串联动态 LoRA 链，并重接下游引用。
  static void _injectDynamicLoraChain({
    required Map<String, Map<String, dynamic>> graph,
    required ComfyUiWorkflowBindings bindings,
    required List<ComfyUiLoraEntry> loras,
  }) {
    final modelSrcId = bindings.modelSourceNodeId!;
    final modelSrcSlot = bindings.modelSourceOutputIndex;
    if (!graph.containsKey(modelSrcId)) return;

    final hasClipSource =
        bindings.clipSourceNodeId != null &&
        bindings.clipSourceOutputIndex != null &&
        graph.containsKey(bindings.clipSourceNodeId);
    final clipSrcId = bindings.clipSourceNodeId;
    final clipSrcSlot = bindings.clipSourceOutputIndex;

    var nextId = _nextSyntheticNodeIdStart(graph);
    var currentModelRef = <Object>[modelSrcId, modelSrcSlot];
    List<Object>? currentClipRef = hasClipSource
        ? <Object>[clipSrcId!, clipSrcSlot!]
        : null;
    final injectedNodeIds = <String>{};

    for (final lora in loras) {
      final newNodeId = '${nextId++}';
      injectedNodeIds.add(newNodeId);
      if (currentClipRef != null) {
        graph[newNodeId] = {
          'class_type': 'LoraLoader',
          'inputs': {
            'model': currentModelRef,
            'clip': currentClipRef,
            'lora_name': lora.name,
            'strength_model': lora.strengthModel,
            'strength_clip': lora.strengthClip,
          },
        };
        currentModelRef = <Object>[newNodeId, 0];
        currentClipRef = <Object>[newNodeId, 1];
      } else {
        graph[newNodeId] = {
          'class_type': 'LoraLoaderModelOnly',
          'inputs': {
            'model': currentModelRef,
            'lora_name': lora.name,
            'strength_model': lora.strengthModel,
          },
        };
        currentModelRef = <Object>[newNodeId, 0];
      }
    }

    // 重接原工作流中所有引用主模型与主 CLIP 输出端口的下游节点（排除刚注入的节点自身）
    for (final entry in graph.entries) {
      if (injectedNodeIds.contains(entry.key)) continue;
      final inputs = asStringMap(entry.value['inputs']);
      if (inputs == null) continue;
      for (final field in inputs.keys.toList(growable: false)) {
        final link = parseNodeLink(inputs[field]);
        if (link == null) continue;
        if (link.$1 == modelSrcId && link.$2 == modelSrcSlot) {
          inputs[field] = <Object>[currentModelRef[0], currentModelRef[1]];
        } else if (hasClipSource &&
            currentClipRef != null &&
            link.$1 == clipSrcId &&
            link.$2 == clipSrcSlot) {
          inputs[field] = <Object>[currentClipRef[0], currentClipRef[1]];
        }
      }
    }
  }

  /// 从 `/history/{prompt_id}` 节点输出表提取成品图引用（`output` 优先于 `temp`）。
  static List<ComfyUiOutputImageRef> extractOutputImagesFromOutputs(
    Map<Object?, Object?> outputsMap,
  ) {
    final persistent = <ComfyUiOutputImageRef>[];
    final temporary = <ComfyUiOutputImageRef>[];

    for (final entry in outputsMap.entries) {
      final nodeId = entry.key.toString();
      final nodeOutput = asStringMap(entry.value);
      final images = nodeOutput?['images'];
      if (images is! List<Object?>) continue;
      for (final rawImg in images) {
        final imgMap = asStringMap(rawImg);
        if (imgMap == null) continue;
        final filename = imgMap['filename'] as String? ?? '';
        if (filename.isEmpty) continue;
        final subfolder = imgMap['subfolder'] as String? ?? '';
        final type = imgMap['type'] as String? ?? 'output';
        final ref = ComfyUiOutputImageRef(
          nodeId: nodeId,
          filename: filename,
          subfolder: subfolder,
          type: type,
        );
        if (type == 'output') {
          persistent.add(ref);
        } else {
          temporary.add(ref);
        }
      }
    }

    return persistent.isNotEmpty ? persistent : temporary;
  }

  /// 解析 ComfyUI 输入字段的连线值 `[sourceNodeId, outputIndex]`。
  static (String, int)? parseNodeLink(Object? value) {
    if (value is! List<Object?> || value.length != 2) return null;
    final rawNode = value[0];
    final rawSlot = value[1];
    if ((rawNode is! String && rawNode is! int) || rawSlot is! num) {
      return null;
    }
    return (rawNode.toString(), rawSlot.toInt());
  }

  // ------------------------- 内部拓扑检索辅助 -------------------------

  static String? _findPrimarySamplerNodeId(
    Map<String, Map<String, dynamic>> graph,
  ) {
    final candidates = <String>[];
    for (final entry in graph.entries) {
      final cls = _classTypeOf(graph, entry.key);
      final inputs = _inputsOf(graph, entry.key);
      final isSampler =
          _samplerClasses.contains(cls) ||
          cls.contains('KSampler') && cls != 'KSamplerSelect' ||
          cls.contains('SamplerCustom') ||
          (inputs.containsKey('steps') &&
              inputs.containsKey('cfg') &&
              inputs.containsKey('sampler_name'));
      if (isSampler) {
        candidates.add(entry.key);
      }
    }
    if (candidates.isEmpty) return null;
    if (candidates.length == 1) return candidates.first;

    // 多采样器场景（如 Base + Hires Fix）：优先选上游主采样器（denoise == 1 且 latent 源自 EmptyLatent）
    int score(String id) {
      final inputs = _inputsOf(graph, id);
      var s = 0;
      final denoise = readJsonNullableDouble(inputs, 'denoise');
      if (denoise == null || denoise >= 0.99) s += 20;
      final latentLink =
          parseNodeLink(inputs['latent_image']) ??
          parseNodeLink(inputs['latent']);
      if (latentLink != null &&
          _traceResolutionNodeId(graph, latentLink.$1) != null) {
        s += 30;
      }
      if (_samplerClasses.contains(_classTypeOf(graph, id))) s += 10;
      return s;
    }

    candidates.sort((a, b) {
      final cmp = score(b).compareTo(score(a));
      return cmp != 0 ? cmp : _compareNodeIds(a, b);
    });
    return candidates.first;
  }

  static String? _resolveGuiderNodeId(
    Map<String, Map<String, dynamic>> graph,
    String samplerNodeId,
  ) {
    final inputs = _inputsOf(graph, samplerNodeId);
    final link = parseNodeLink(inputs['guider']);
    if (link == null || !graph.containsKey(link.$1)) return null;
    return link.$1;
  }

  static ComfyUiSlotRef? _directScalarSlot(
    Map<String, Map<String, dynamic>> graph,
    String nodeId,
    List<String> fields,
  ) {
    final inputs = _inputsOf(graph, nodeId);
    for (final field in fields) {
      if (!inputs.containsKey(field)) continue;
      if (parseNodeLink(inputs[field]) != null) continue;
      return ComfyUiSlotRef(nodeId: nodeId, field: field);
    }
    return null;
  }

  static ComfyUiSlotRef? _traceScalarSlotFromInput(
    Map<String, Map<String, dynamic>> graph,
    String startNodeId,
    List<String> linkFields,
    List<String> targetFields,
  ) {
    final inputs = _inputsOf(graph, startNodeId);
    for (final linkField in linkFields) {
      final link = parseNodeLink(inputs[linkField]);
      if (link == null || !graph.containsKey(link.$1)) continue;
      final direct = _directScalarSlot(graph, link.$1, targetFields);
      if (direct != null) return direct;
    }
    return null;
  }

  static ComfyUiSlotRef? _tracePromptSlot(
    Map<String, Map<String, dynamic>> graph,
    String startNodeId,
  ) {
    final visited = <String>{};
    final queue = <String>[startNodeId];
    while (queue.isNotEmpty && visited.length < 32) {
      final nodeId = queue.removeAt(0);
      if (!visited.add(nodeId) || !graph.containsKey(nodeId)) continue;
      final cls = _classTypeOf(graph, nodeId);
      final inputs = _inputsOf(graph, nodeId);

      // 跳过无文本的 ConditioningZeroOut 等占位节点
      if (cls == 'ConditioningZeroOut') continue;

      final isTextNode =
          cls.contains('TextEncode') ||
          cls.contains('Prompt') ||
          cls.contains('String') ||
          cls.contains('CLIPText');
      if (isTextNode) {
        for (final field in _promptTextFields) {
          final val = inputs[field];
          if (val is String) {
            return ComfyUiSlotRef(nodeId: nodeId, field: field);
          }
          final linkedText = parseNodeLink(val);
          if (linkedText != null && !visited.contains(linkedText.$1)) {
            queue.add(linkedText.$1);
          }
        }
      }

      // 沿常见 conditioning / text 透传输入继续向上游回溯
      for (final passField in const [
        'conditioning',
        'conditioning_1',
        'positive',
        'text',
        'string',
        'prompt',
      ]) {
        final link = parseNodeLink(inputs[passField]);
        if (link != null && !visited.contains(link.$1)) {
          queue.add(link.$1);
        }
      }
    }
    return null;
  }

  static ComfyUiSlotRef? _traceGuidanceSlot(
    Map<String, Map<String, dynamic>> graph,
    String startNodeId,
  ) {
    final visited = <String>{};
    final queue = <String>[startNodeId];
    while (queue.isNotEmpty && visited.length < 16) {
      final nodeId = queue.removeAt(0);
      if (!visited.add(nodeId) || !graph.containsKey(nodeId)) continue;
      final inputs = _inputsOf(graph, nodeId);
      if (inputs['guidance'] is num) {
        return ComfyUiSlotRef(nodeId: nodeId, field: 'guidance');
      }
      for (final passField in const ['conditioning', 'positive']) {
        final link = parseNodeLink(inputs[passField]);
        if (link != null && !visited.contains(link.$1)) {
          queue.add(link.$1);
        }
      }
    }
    return null;
  }

  static String? _traceResolutionNodeId(
    Map<String, Map<String, dynamic>> graph,
    String startNodeId,
  ) {
    final visited = <String>{};
    final queue = <String>[startNodeId];
    while (queue.isNotEmpty && visited.length < 16) {
      final nodeId = queue.removeAt(0);
      if (!visited.add(nodeId) || !graph.containsKey(nodeId)) continue;
      final inputs = _inputsOf(graph, nodeId);
      if (inputs['width'] is num && inputs['height'] is num) {
        return nodeId;
      }
      for (final passField in const ['samples', 'latent', 'latent_image']) {
        final link = parseNodeLink(inputs[passField]);
        if (link != null && !visited.contains(link.$1)) {
          queue.add(link.$1);
        }
      }
    }
    return null;
  }

  static (String, int) _traceBaseModelSource(
    Map<String, Map<String, dynamic>> graph,
    String startNodeId,
    int startSlot,
  ) {
    var currentId = startNodeId;
    var currentSlot = startSlot;
    final visited = <String>{};
    while (visited.add(currentId) && graph.containsKey(currentId)) {
      final cls = _classTypeOf(graph, currentId);
      if (_modelLoaderClasses.contains(cls) ||
          cls.contains('CheckpointLoader') ||
          cls.contains('UNETLoader') ||
          cls.contains('UnetLoader') ||
          cls.contains('DiffusionModelLoader')) {
        return (currentId, currentSlot);
      }
      final inputs = _inputsOf(graph, currentId);
      final upstream = parseNodeLink(inputs['model']);
      if (upstream == null || !graph.containsKey(upstream.$1)) {
        break;
      }
      currentId = upstream.$1;
      currentSlot = upstream.$2;
    }
    return (currentId, currentSlot);
  }

  static (String, int) _traceBaseClipSource(
    Map<String, Map<String, dynamic>> graph,
    String startNodeId,
    int startSlot,
  ) {
    var currentId = startNodeId;
    var currentSlot = startSlot;
    final visited = <String>{};
    while (visited.add(currentId) && graph.containsKey(currentId)) {
      final cls = _classTypeOf(graph, currentId);
      if (_clipLoaderClasses.contains(cls) ||
          cls.contains('CLIPLoader') ||
          cls.contains('ClipLoader') ||
          cls.contains('CheckpointLoader')) {
        return (currentId, currentSlot);
      }
      final inputs = _inputsOf(graph, currentId);
      final upstream = parseNodeLink(inputs['clip']);
      if (upstream == null || !graph.containsKey(upstream.$1)) {
        break;
      }
      currentId = upstream.$1;
      currentSlot = upstream.$2;
    }
    return (currentId, currentSlot);
  }

  static (ComfyUiSlotRef?, ComfyUiSlotRef?) _fallbackPromptSlots(
    Map<String, Map<String, dynamic>> graph, {
    String? excludeNodeId,
  }) {
    final candidates = <ComfyUiSlotRef>[];
    final ids = graph.keys.toList()..sort(_compareNodeIds);
    for (final id in ids) {
      if (id == excludeNodeId) continue;
      final cls = _classTypeOf(graph, id);
      if (!cls.contains('CLIPTextEncode')) continue;
      final inputs = _inputsOf(graph, id);
      if (inputs['text'] is String) {
        candidates.add(ComfyUiSlotRef(nodeId: id, field: 'text'));
      }
    }
    if (candidates.isEmpty) return (null, null);
    if (candidates.length == 1) return (candidates.first, null);
    return (candidates[0], candidates[1]);
  }

  static String? _fallbackResolutionNodeId(
    Map<String, Map<String, dynamic>> graph,
  ) {
    final ids = graph.keys.toList()..sort(_compareNodeIds);
    for (final id in ids) {
      final cls = _classTypeOf(graph, id);
      final inputs = _inputsOf(graph, id);
      if (cls.contains('Empty') &&
          cls.contains('Latent') &&
          inputs['width'] is num &&
          inputs['height'] is num) {
        return id;
      }
    }
    return null;
  }

  static String _classTypeOf(
    Map<String, Map<String, dynamic>> graph,
    String nodeId,
  ) => graph[nodeId]?['class_type'] as String? ?? '';

  static Map<String, dynamic> _inputsOf(
    Map<String, Map<String, dynamic>> graph,
    String nodeId,
  ) => asStringMap(graph[nodeId]?['inputs']) ?? <String, dynamic>{};

  static String? _titleOf(
    Map<String, Map<String, dynamic>> graph,
    String nodeId,
    Map<String, ComfyUiNodeLayout> layouts,
  ) {
    final layoutTitle = layouts[nodeId]?.title?.trim();
    if (layoutTitle != null && layoutTitle.isNotEmpty) return layoutTitle;
    final meta = asStringMap(graph[nodeId]?['_meta']);
    final metaTitle = (meta?['title'] as String?)?.trim();
    if (metaTitle != null && metaTitle.isNotEmpty) return metaTitle;
    return null;
  }

  static void _setScalarInput(
    Map<String, Map<String, dynamic>> graph,
    String nodeId,
    String field,
    Object? value,
  ) {
    final node = graph[nodeId];
    if (node == null) return;
    final inputs = asStringMap(node['inputs']);
    if (inputs == null) return;
    if (parseNodeLink(inputs[field]) != null) return; // 不覆盖已被连线的端口
    inputs[field] = value;
  }

  static (String, String)? _splitCompositeKey(String key) {
    final sep = key.indexOf('::');
    if (sep <= 0 || sep + 2 >= key.length) return null;
    return (key.substring(0, sep), key.substring(sep + 2));
  }

  static int _nextSyntheticNodeIdStart(
    Map<String, Map<String, dynamic>> graph,
  ) {
    var maxId = 0;
    for (final key in graph.keys) {
      final parsed = int.tryParse(key);
      if (parsed != null && parsed > maxId) {
        maxId = parsed;
      }
    }
    return maxId + 1000;
  }

  static int _compareNodeIds(String a, String b) {
    final ai = int.tryParse(a);
    final bi = int.tryParse(b);
    if (ai != null && bi != null) return ai.compareTo(bi);
    return a.compareTo(b);
  }

  static Map<String, dynamic> _deepCopyMap(Map<Object?, Object?> source) {
    final copy = <String, dynamic>{};
    for (final entry in source.entries) {
      copy[entry.key.toString()] = _deepCopyValue(entry.value);
    }
    return copy;
  }

  static Object? _deepCopyValue(Object? value) {
    if (value is Map<Object?, Object?>) {
      return _deepCopyMap(value);
    }
    if (value is List<Object?>) {
      return [for (final item in value) _deepCopyValue(item)];
    }
    return value;
  }
}
