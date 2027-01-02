/// ComfyUI 原生 REST + WebSocket 直连领域模型。
///
/// 覆盖服务状态快照、工作流模板、拓扑槽位绑定、动态模型组件（Checkpoint / UNET / TE / VAE）、
/// 动态 LoRA 栈与组合预设、选项目录及 WebSocket 实时执行事件。
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable;
import 'package:novelai_harness/core/utils/json_read_helpers.dart';

/// ComfyUI 连接状态 (供生成坞 / 参数页 / 标题栏状态条展示)
enum ComfyUiConnectionStatus { disconnected, connecting, connected }

/// ComfyUI 服务器信息快照 (来自原生 `GET /system_stats`)
@immutable
class ComfyUiServerInfo {
  final String baseUrl;
  final String? comfyUiVersion;
  final String? pytorchVersion;
  final String? os;
  final String? deviceName;
  final int? vramTotalBytes;
  final int? vramFreeBytes;

  const ComfyUiServerInfo({
    required this.baseUrl,
    this.comfyUiVersion,
    this.pytorchVersion,
    this.os,
    this.deviceName,
    this.vramTotalBytes,
    this.vramFreeBytes,
  });

  /// 从 `/system_stats` 响应 JSON 解析服务端与 GPU 信息。
  factory ComfyUiServerInfo.fromSystemStats(
    Map<Object?, Object?> json, {
    required String baseUrl,
  }) {
    final system = asStringMap(json['system']);
    final devices = json['devices'];
    Map<String, dynamic>? primaryDevice;
    if (devices is List<Object?>) {
      for (final item in devices) {
        final mapped = asStringMap(item);
        if (mapped != null) {
          primaryDevice = mapped;
          break;
        }
      }
    }
    return ComfyUiServerInfo(
      baseUrl: baseUrl,
      comfyUiVersion: system?['comfyui_version'] as String?,
      pytorchVersion: system?['pytorch_version'] as String?,
      os: system?['os'] as String?,
      deviceName: primaryDevice?['name'] as String?,
      vramTotalBytes: primaryDevice != null
          ? readJsonNullableInt(primaryDevice, 'vram_total')
          : null,
      vramFreeBytes: primaryDevice != null
          ? readJsonNullableInt(primaryDevice, 'vram_free')
          : null,
    );
  }
}

/// 工作流画布上单个节点的排版几何与标题元信息
@immutable
class ComfyUiNodeLayout {
  final String nodeId;
  final double x;
  final double y;
  final double width;
  final double height;
  final String? title;
  final String? color;
  final String? bgColor;

  const ComfyUiNodeLayout({
    required this.nodeId,
    required this.x,
    required this.y,
    this.width = 240.0,
    this.height = 140.0,
    this.title,
    this.color,
    this.bgColor,
  });

  ComfyUiNodeLayout copyWith({
    double? x,
    double? y,
    double? width,
    double? height,
    String? title,
    String? color,
    String? bgColor,
  }) {
    return ComfyUiNodeLayout(
      nodeId: nodeId,
      x: x ?? this.x,
      y: y ?? this.y,
      width: width ?? this.width,
      height: height ?? this.height,
      title: title ?? this.title,
      color: color ?? this.color,
      bgColor: bgColor ?? this.bgColor,
    );
  }

  Map<String, dynamic> toJson() => {
    'nodeId': nodeId,
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    if (title != null && title!.isNotEmpty) 'title': title,
    if (color != null && color!.isNotEmpty) 'color': color,
    if (bgColor != null && bgColor!.isNotEmpty) 'bgColor': bgColor,
  };

  factory ComfyUiNodeLayout.fromJson(
    Map<Object?, Object?> json, {
    String? fallbackNodeId,
  }) {
    return ComfyUiNodeLayout(
      nodeId: (json['nodeId'] as String?) ?? fallbackNodeId ?? '',
      x: readJsonDouble(json, 'x'),
      y: readJsonDouble(json, 'y'),
      width: readJsonDouble(json, 'width', 240.0),
      height: readJsonDouble(json, 'height', 140.0),
      title: json['title'] as String?,
      color: json['color'] as String?,
      bgColor: json['bgColor'] as String?,
    );
  }
}

/// 指向工作流中某个节点输入字段的精确坐标（如节点 6 的 `text`）
@immutable
class ComfyUiSlotRef {
  final String nodeId;
  final String field;

  const ComfyUiSlotRef({required this.nodeId, required this.field});

  String get key => '$nodeId::$field';

  Map<String, dynamic> toJson() => {'nodeId': nodeId, 'field': field};

  static ComfyUiSlotRef? fromJson(Object? raw) {
    final map = asStringMap(raw);
    if (map == null) return null;
    final nodeId = map['nodeId'] as String? ?? '';
    final field = map['field'] as String? ?? '';
    if (nodeId.isEmpty || field.isEmpty) return null;
    return ComfyUiSlotRef(nodeId: nodeId, field: field);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComfyUiSlotRef && nodeId == other.nodeId && field == other.field;

  @override
  int get hashCode => Object.hash(nodeId, field);
}

/// 工作流模板的能力槽位绑定（由图拓扑自动识别，并支持用户在画布/设置中覆盖）
@immutable
class ComfyUiWorkflowBindings {
  final ComfyUiSlotRef? positivePrompt;
  final ComfyUiSlotRef? negativePrompt;
  final String? resolutionNodeId;
  final String? samplerNodeId;
  final ComfyUiSlotRef? stepsSlot;
  final ComfyUiSlotRef? cfgSlot;
  final ComfyUiSlotRef? seedSlot;
  final ComfyUiSlotRef? samplerNameSlot;
  final ComfyUiSlotRef? schedulerSlot;
  final ComfyUiSlotRef? denoiseSlot;

  /// 主模型源节点与输出端口索引（用于动态 LoRA 链注入）
  final String? modelSourceNodeId;
  final int modelSourceOutputIndex;

  /// 主 CLIP / TE 源节点与输出端口索引（为空时 LoRA 注入退化为 LoraLoaderModelOnly）
  final String? clipSourceNodeId;
  final int? clipSourceOutputIndex;

  const ComfyUiWorkflowBindings({
    this.positivePrompt,
    this.negativePrompt,
    this.resolutionNodeId,
    this.samplerNodeId,
    this.stepsSlot,
    this.cfgSlot,
    this.seedSlot,
    this.samplerNameSlot,
    this.schedulerSlot,
    this.denoiseSlot,
    this.modelSourceNodeId,
    this.modelSourceOutputIndex = 0,
    this.clipSourceNodeId,
    this.clipSourceOutputIndex,
  });

  static const ComfyUiWorkflowBindings empty = ComfyUiWorkflowBindings();

  /// 是否已识别出至少一个可驱动的核心槽位
  bool get hasAnyBinding =>
      positivePrompt != null ||
      negativePrompt != null ||
      resolutionNodeId != null ||
      samplerNodeId != null;

  /// 是否具备动态注入 LoRA 链的条件（已知主模型源节点）
  bool get supportsDynamicLora =>
      modelSourceNodeId != null && modelSourceNodeId!.isNotEmpty;

  ComfyUiWorkflowBindings copyWith({
    ComfyUiSlotRef? positivePrompt,
    bool clearPositivePrompt = false,
    ComfyUiSlotRef? negativePrompt,
    bool clearNegativePrompt = false,
    String? resolutionNodeId,
    bool clearResolutionNodeId = false,
    String? samplerNodeId,
    bool clearSamplerNodeId = false,
    ComfyUiSlotRef? stepsSlot,
    bool clearStepsSlot = false,
    ComfyUiSlotRef? cfgSlot,
    bool clearCfgSlot = false,
    ComfyUiSlotRef? seedSlot,
    bool clearSeedSlot = false,
    ComfyUiSlotRef? samplerNameSlot,
    bool clearSamplerNameSlot = false,
    ComfyUiSlotRef? schedulerSlot,
    bool clearSchedulerSlot = false,
    ComfyUiSlotRef? denoiseSlot,
    bool clearDenoiseSlot = false,
    String? modelSourceNodeId,
    int? modelSourceOutputIndex,
    String? clipSourceNodeId,
    int? clipSourceOutputIndex,
    bool clearClipSource = false,
  }) {
    return ComfyUiWorkflowBindings(
      positivePrompt: clearPositivePrompt
          ? null
          : (positivePrompt ?? this.positivePrompt),
      negativePrompt: clearNegativePrompt
          ? null
          : (negativePrompt ?? this.negativePrompt),
      resolutionNodeId: clearResolutionNodeId
          ? null
          : (resolutionNodeId ?? this.resolutionNodeId),
      samplerNodeId: clearSamplerNodeId
          ? null
          : (samplerNodeId ?? this.samplerNodeId),
      stepsSlot: clearStepsSlot ? null : (stepsSlot ?? this.stepsSlot),
      cfgSlot: clearCfgSlot ? null : (cfgSlot ?? this.cfgSlot),
      seedSlot: clearSeedSlot ? null : (seedSlot ?? this.seedSlot),
      samplerNameSlot: clearSamplerNameSlot
          ? null
          : (samplerNameSlot ?? this.samplerNameSlot),
      schedulerSlot: clearSchedulerSlot
          ? null
          : (schedulerSlot ?? this.schedulerSlot),
      denoiseSlot: clearDenoiseSlot ? null : (denoiseSlot ?? this.denoiseSlot),
      modelSourceNodeId: modelSourceNodeId ?? this.modelSourceNodeId,
      modelSourceOutputIndex:
          modelSourceOutputIndex ?? this.modelSourceOutputIndex,
      clipSourceNodeId: clearClipSource
          ? null
          : (clipSourceNodeId ?? this.clipSourceNodeId),
      clipSourceOutputIndex: clearClipSource
          ? null
          : (clipSourceOutputIndex ?? this.clipSourceOutputIndex),
    );
  }

  Map<String, dynamic> toJson() => {
    if (positivePrompt != null) 'positivePrompt': positivePrompt!.toJson(),
    if (negativePrompt != null) 'negativePrompt': negativePrompt!.toJson(),
    if (resolutionNodeId != null) 'resolutionNodeId': resolutionNodeId,
    if (samplerNodeId != null) 'samplerNodeId': samplerNodeId,
    if (stepsSlot != null) 'stepsSlot': stepsSlot!.toJson(),
    if (cfgSlot != null) 'cfgSlot': cfgSlot!.toJson(),
    if (seedSlot != null) 'seedSlot': seedSlot!.toJson(),
    if (samplerNameSlot != null) 'samplerNameSlot': samplerNameSlot!.toJson(),
    if (schedulerSlot != null) 'schedulerSlot': schedulerSlot!.toJson(),
    if (denoiseSlot != null) 'denoiseSlot': denoiseSlot!.toJson(),
    if (modelSourceNodeId != null) 'modelSourceNodeId': modelSourceNodeId,
    'modelSourceOutputIndex': modelSourceOutputIndex,
    if (clipSourceNodeId != null) 'clipSourceNodeId': clipSourceNodeId,
    if (clipSourceOutputIndex != null)
      'clipSourceOutputIndex': clipSourceOutputIndex,
  };

  factory ComfyUiWorkflowBindings.fromJson(Object? raw) {
    final map = asStringMap(raw);
    if (map == null) return empty;
    return ComfyUiWorkflowBindings(
      positivePrompt: ComfyUiSlotRef.fromJson(map['positivePrompt']),
      negativePrompt: ComfyUiSlotRef.fromJson(map['negativePrompt']),
      resolutionNodeId: map['resolutionNodeId'] as String?,
      samplerNodeId: map['samplerNodeId'] as String?,
      stepsSlot: ComfyUiSlotRef.fromJson(map['stepsSlot']),
      cfgSlot: ComfyUiSlotRef.fromJson(map['cfgSlot']),
      seedSlot: ComfyUiSlotRef.fromJson(map['seedSlot']),
      samplerNameSlot: ComfyUiSlotRef.fromJson(map['samplerNameSlot']),
      schedulerSlot: ComfyUiSlotRef.fromJson(map['schedulerSlot']),
      denoiseSlot: ComfyUiSlotRef.fromJson(map['denoiseSlot']),
      modelSourceNodeId: map['modelSourceNodeId'] as String?,
      modelSourceOutputIndex: readJsonInt(map, 'modelSourceOutputIndex'),
      clipSourceNodeId: map['clipSourceNodeId'] as String?,
      clipSourceOutputIndex: readJsonNullableInt(map, 'clipSourceOutputIndex'),
    );
  }
}

/// 本地模型组件类型（从工作流加载器节点自动反推）
enum ComfyUiModelComponentKind { checkpoint, unet, clip, vae }

/// 工作流中检测到的单个可切换模型组件槽位（Checkpoint / UNET / TE / VAE）
@immutable
class ComfyUiModelComponentSlot {
  final String nodeId;
  final String classType;
  final String field;
  final ComfyUiModelComponentKind kind;
  final String label;
  final String defaultValue;

  const ComfyUiModelComponentSlot({
    required this.nodeId,
    required this.classType,
    required this.field,
    required this.kind,
    required this.label,
    required this.defaultValue,
  });

  /// 用于查询 `/object_info` 下拉清单的键
  String get catalogKey => '$classType::$field';

  /// 用于持久化用户模型覆写选择的键
  String get overrideKey => '$nodeId::$field';
}

/// 动态 LoRA 栈中的单条配置
@immutable
class ComfyUiLoraEntry {
  final String id;
  final String name;
  final bool enabled;
  final double strengthModel;
  final double strengthClip;

  const ComfyUiLoraEntry({
    required this.id,
    required this.name,
    this.enabled = true,
    this.strengthModel = 1.0,
    this.strengthClip = 1.0,
  });

  ComfyUiLoraEntry copyWith({
    String? id,
    String? name,
    bool? enabled,
    double? strengthModel,
    double? strengthClip,
  }) {
    return ComfyUiLoraEntry(
      id: id ?? this.id,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      strengthModel: strengthModel ?? this.strengthModel,
      strengthClip: strengthClip ?? this.strengthClip,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'strengthModel': strengthModel,
    'strengthClip': strengthClip,
  };

  factory ComfyUiLoraEntry.fromJson(Map<Object?, Object?> json) {
    return ComfyUiLoraEntry(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? true,
      strengthModel: readJsonDouble(json, 'strengthModel', 1.0),
      strengthClip: readJsonDouble(json, 'strengthClip', 1.0),
    );
  }
}

/// 可复用的 LoRA 组合预设
@immutable
class ComfyUiLoraComboPreset {
  final String id;
  final String name;
  final List<ComfyUiLoraEntry> loras;
  final DateTime updatedAt;

  const ComfyUiLoraComboPreset({
    required this.id,
    required this.name,
    required this.loras,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'loras': [for (final item in loras) item.toJson()],
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory ComfyUiLoraComboPreset.fromJson(Map<Object?, Object?> json) {
    final rawLoras = json['loras'];
    final parsedLoras = <ComfyUiLoraEntry>[];
    if (rawLoras is List<Object?>) {
      for (final item in rawLoras) {
        final map = asStringMap(item);
        if (map != null) {
          parsedLoras.add(ComfyUiLoraEntry.fromJson(map));
        }
      }
    }
    final rawTime = json['updatedAt'] as String?;
    return ComfyUiLoraComboPreset(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      loras: parsedLoras,
      updatedAt:
          (rawTime != null ? DateTime.tryParse(rawTime) : null) ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// 单个持久化 ComfyUI 工作流模板
@immutable
class ComfyUiWorkflowPreset {
  final String id;
  final String name;

  /// 可直接提交 `POST /prompt` 的 API 节点图：`nodeId -> {class_type, inputs, _meta?}`
  final Map<String, Map<String, dynamic>> apiGraph;

  /// 节点画布坐标与标题元信息（来自 `extra_pnginfo.workflow` 或自动拓扑布局）
  final Map<String, ComfyUiNodeLayout> nodeLayouts;

  /// 能力槽位绑定（自动识别 + 用户覆盖）
  final ComfyUiWorkflowBindings bindings;

  /// 模型组件覆写：`nodeId::field -> 文件名`（缺省或空串代表跟随工作流默认值）
  final Map<String, String> modelOverrides;

  /// 画布内联修改的任意节点标量参数：`nodeId::field -> String/num/bool`
  final Map<String, Object?> scalarOverrides;

  /// 该工作流当前挂载的动态 LoRA 栈
  final List<ComfyUiLoraEntry> loras;

  final DateTime createdAt;
  final DateTime updatedAt;

  const ComfyUiWorkflowPreset({
    required this.id,
    required this.name,
    required this.apiGraph,
    this.nodeLayouts = const {},
    this.bindings = ComfyUiWorkflowBindings.empty,
    this.modelOverrides = const {},
    this.scalarOverrides = const {},
    this.loras = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  ComfyUiWorkflowPreset copyWith({
    String? id,
    String? name,
    Map<String, Map<String, dynamic>>? apiGraph,
    Map<String, ComfyUiNodeLayout>? nodeLayouts,
    ComfyUiWorkflowBindings? bindings,
    Map<String, String>? modelOverrides,
    Map<String, Object?>? scalarOverrides,
    List<ComfyUiLoraEntry>? loras,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ComfyUiWorkflowPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      apiGraph: apiGraph ?? this.apiGraph,
      nodeLayouts: nodeLayouts ?? this.nodeLayouts,
      bindings: bindings ?? this.bindings,
      modelOverrides: modelOverrides ?? this.modelOverrides,
      scalarOverrides: scalarOverrides ?? this.scalarOverrides,
      loras: loras ?? this.loras,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'apiGraph': apiGraph,
    'nodeLayouts': {
      for (final entry in nodeLayouts.entries) entry.key: entry.value.toJson(),
    },
    'bindings': bindings.toJson(),
    'modelOverrides': modelOverrides,
    'scalarOverrides': scalarOverrides,
    'loras': [for (final item in loras) item.toJson()],
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory ComfyUiWorkflowPreset.fromJson(Map<Object?, Object?> json) {
    final parsedGraph = <String, Map<String, dynamic>>{};
    final rawGraph = asStringMap(json['apiGraph']);
    if (rawGraph != null) {
      for (final entry in rawGraph.entries) {
        final nodeMap = asStringMap(entry.value);
        if (nodeMap != null) {
          parsedGraph[entry.key] = nodeMap;
        }
      }
    }

    final parsedLayouts = <String, ComfyUiNodeLayout>{};
    final rawLayouts = asStringMap(json['nodeLayouts']);
    if (rawLayouts != null) {
      for (final entry in rawLayouts.entries) {
        final layoutMap = asStringMap(entry.value);
        if (layoutMap != null) {
          parsedLayouts[entry.key] = ComfyUiNodeLayout.fromJson(
            layoutMap,
            fallbackNodeId: entry.key,
          );
        }
      }
    }

    final parsedModelOverrides = <String, String>{};
    final rawModelOverrides = asStringMap(json['modelOverrides']);
    if (rawModelOverrides != null) {
      for (final entry in rawModelOverrides.entries) {
        if (entry.value is String) {
          parsedModelOverrides[entry.key] = entry.value as String;
        }
      }
    }

    final parsedScalarOverrides = <String, Object?>{};
    final rawScalarOverrides = asStringMap(json['scalarOverrides']);
    if (rawScalarOverrides != null) {
      parsedScalarOverrides.addAll(rawScalarOverrides);
    }

    final parsedLoras = <ComfyUiLoraEntry>[];
    final rawLoras = json['loras'];
    if (rawLoras is List<Object?>) {
      for (final item in rawLoras) {
        final map = asStringMap(item);
        if (map != null) {
          parsedLoras.add(ComfyUiLoraEntry.fromJson(map));
        }
      }
    }

    final now = DateTime.now();
    final createdRaw = json['createdAt'] as String?;
    final updatedRaw = json['updatedAt'] as String?;
    return ComfyUiWorkflowPreset(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Workflow',
      apiGraph: parsedGraph,
      nodeLayouts: parsedLayouts,
      bindings: ComfyUiWorkflowBindings.fromJson(json['bindings']),
      modelOverrides: parsedModelOverrides,
      scalarOverrides: parsedScalarOverrides,
      loras: parsedLoras,
      createdAt:
          (createdRaw != null ? DateTime.tryParse(createdRaw) : null) ?? now,
      updatedAt:
          (updatedRaw != null ? DateTime.tryParse(updatedRaw) : null) ?? now,
    );
  }
}

/// ComfyUI 工作流与 LoRA 组合持久化根对象
@immutable
class ComfyUiWorkflowStoreData {
  final List<ComfyUiWorkflowPreset> workflows;
  final String? activeWorkflowId;
  final List<ComfyUiLoraComboPreset> loraCombos;

  const ComfyUiWorkflowStoreData({
    this.workflows = const [],
    this.activeWorkflowId,
    this.loraCombos = const [],
  });

  static const ComfyUiWorkflowStoreData empty = ComfyUiWorkflowStoreData();

  ComfyUiWorkflowPreset? get activeWorkflow {
    if (workflows.isEmpty) return null;
    if (activeWorkflowId != null) {
      for (final w in workflows) {
        if (w.id == activeWorkflowId) return w;
      }
    }
    return workflows.first;
  }

  ComfyUiWorkflowStoreData copyWith({
    List<ComfyUiWorkflowPreset>? workflows,
    String? activeWorkflowId,
    bool clearActiveWorkflowId = false,
    List<ComfyUiLoraComboPreset>? loraCombos,
  }) {
    return ComfyUiWorkflowStoreData(
      workflows: workflows ?? this.workflows,
      activeWorkflowId: clearActiveWorkflowId
          ? null
          : (activeWorkflowId ?? this.activeWorkflowId),
      loraCombos: loraCombos ?? this.loraCombos,
    );
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'activeWorkflowId': activeWorkflowId,
    'workflows': [for (final w in workflows) w.toJson()],
    'loraCombos': [for (final c in loraCombos) c.toJson()],
  };

  factory ComfyUiWorkflowStoreData.fromJson(Map<Object?, Object?> json) {
    final workflows = <ComfyUiWorkflowPreset>[];
    final rawWorkflows = json['workflows'];
    if (rawWorkflows is List<Object?>) {
      for (final item in rawWorkflows) {
        final map = asStringMap(item);
        if (map != null) {
          workflows.add(ComfyUiWorkflowPreset.fromJson(map));
        }
      }
    }
    final combos = <ComfyUiLoraComboPreset>[];
    final rawCombos = json['loraCombos'];
    if (rawCombos is List<Object?>) {
      for (final item in rawCombos) {
        final map = asStringMap(item);
        if (map != null) {
          combos.add(ComfyUiLoraComboPreset.fromJson(map));
        }
      }
    }
    return ComfyUiWorkflowStoreData(
      workflows: workflows,
      activeWorkflowId: json['activeWorkflowId'] as String?,
      loraCombos: combos,
    );
  }
}

/// ComfyUI 服务器实时可用的采样器、调度器、LoRA 与动态节点字段枚举清单。
///
/// 由标准 `/object_info/<class_type>` 端点按需拉取，自动适配服务器实际安装的
/// Checkpoint / UNET / CLIP(TE) / VAE / LoRA 与扩展采样器。
@immutable
class ComfyUiOptionCatalog {
  final List<String> samplers;
  final List<String> schedulers;
  final List<String> loras;

  /// 按 `$classType::$field` 索引的动态下拉枚举清单
  final Map<String, List<String>> fieldOptions;

  const ComfyUiOptionCatalog({
    this.samplers = const [],
    this.schedulers = const [],
    this.loras = const [],
    this.fieldOptions = const {},
  });

  static const ComfyUiOptionCatalog empty = ComfyUiOptionCatalog();

  List<String> optionsFor(String classType, String field) =>
      fieldOptions['$classType::$field'] ?? const [];

  bool get isEmpty =>
      samplers.isEmpty &&
      schedulers.isEmpty &&
      loras.isEmpty &&
      fieldOptions.isEmpty;

  bool get isNotEmpty => !isEmpty;

  ComfyUiOptionCatalog copyWith({
    List<String>? samplers,
    List<String>? schedulers,
    List<String>? loras,
    Map<String, List<String>>? fieldOptions,
  }) {
    return ComfyUiOptionCatalog(
      samplers: samplers ?? this.samplers,
      schedulers: schedulers ?? this.schedulers,
      loras: loras ?? this.loras,
      fieldOptions: fieldOptions ?? this.fieldOptions,
    );
  }
}

/// ComfyUI 执行完成后产出的单张图片引用（传给 `GET /view` 拉取字节）
@immutable
class ComfyUiOutputImageRef {
  final String nodeId;
  final String filename;
  final String subfolder;
  final String type;

  const ComfyUiOutputImageRef({
    required this.nodeId,
    required this.filename,
    this.subfolder = '',
    this.type = 'output',
  });

  Map<String, String> toViewQuery() => {
    'filename': filename,
    if (subfolder.isNotEmpty) 'subfolder': subfolder,
    'type': type,
  };
}

/// `POST /prompt` 返回的排队凭据
@immutable
class ComfyUiQueuedPrompt {
  final String promptId;
  final int number;
  final Map<String, dynamic> nodeErrors;

  const ComfyUiQueuedPrompt({
    required this.promptId,
    required this.number,
    this.nodeErrors = const {},
  });

  bool get hasNodeErrors => nodeErrors.isNotEmpty;
}

/// WebSocket `/ws` 实时执行事件流
sealed class ComfyUiExecutionEvent {
  const ComfyUiExecutionEvent();
}

/// 服务端队列状态变化
final class ComfyUiStatusEvent extends ComfyUiExecutionEvent {
  final int queueRemaining;

  const ComfyUiStatusEvent({required this.queueRemaining});
}

/// 指定 prompt_id 开始执行
final class ComfyUiExecutionStartEvent extends ComfyUiExecutionEvent {
  final String promptId;

  const ComfyUiExecutionStartEvent({required this.promptId});
}

/// 命中缓存而跳过的节点列表
final class ComfyUiExecutionCachedEvent extends ComfyUiExecutionEvent {
  final String promptId;
  final List<String> nodes;

  const ComfyUiExecutionCachedEvent({
    required this.promptId,
    required this.nodes,
  });
}

/// 正在执行某节点（[nodeId] 为 null 代表该 prompt 执行完毕）
final class ComfyUiNodeExecutingEvent extends ComfyUiExecutionEvent {
  final String? promptId;
  final String? nodeId;

  const ComfyUiNodeExecutingEvent({
    required this.promptId,
    required this.nodeId,
  });

  bool get isCompleted => nodeId == null;
}

/// 采样器等节点的实时步数进度
final class ComfyUiNodeProgressEvent extends ComfyUiExecutionEvent {
  final String? promptId;
  final String? nodeId;
  final int value;
  final int max;

  const ComfyUiNodeProgressEvent({
    required this.promptId,
    required this.nodeId,
    required this.value,
    required this.max,
  });
}

/// WebSocket 二进制帧推送的潜空间实时预览图字节 (JPEG/PNG)
final class ComfyUiPreviewImageEvent extends ComfyUiExecutionEvent {
  final Uint8List imageBytes;

  const ComfyUiPreviewImageEvent({required this.imageBytes});
}

/// 某个输出节点执行完成并产出图片列表
final class ComfyUiNodeExecutedEvent extends ComfyUiExecutionEvent {
  final String promptId;
  final String nodeId;
  final List<ComfyUiOutputImageRef> images;

  const ComfyUiNodeExecutedEvent({
    required this.promptId,
    required this.nodeId,
    required this.images,
  });
}

/// 服务端节点执行出错
final class ComfyUiExecutionErrorEvent extends ComfyUiExecutionEvent {
  final String promptId;
  final String? nodeId;
  final String? nodeType;
  final String message;

  const ComfyUiExecutionErrorEvent({
    required this.promptId,
    required this.nodeId,
    required this.nodeType,
    required this.message,
  });
}

/// 服务端确认当前执行被中断
final class ComfyUiExecutionInterruptedEvent extends ComfyUiExecutionEvent {
  final String? promptId;

  const ComfyUiExecutionInterruptedEvent({this.promptId});
}

/// ComfyUI 通信与协议异常
class ComfyUiException implements Exception {
  final String message;

  /// 是否为「连不上服务」类错误 (用于 UI 区分地址错误与协议/执行错误)
  final bool isConnectionError;

  const ComfyUiException(this.message, {this.isConnectionError = false});

  @override
  String toString() => message;
}

// ------------------------- Phase 1B 迁移前过渡兼容别名 -------------------------
// 下方过渡符号将在 Phase 1B 完成控制器与 UI 全面切换后移除。

typedef ComfyUiBridgeException = ComfyUiException;

/// 旧版 PromptToolkit Bridge 注册表快照（Phase 1B 移除）
class ComfyUiBridgeState {
  final List<String> promptNodeIds;
  final List<String> resolutionNodeIds;
  final List<String> paramsNodeIds;
  final String baseUrl;

  const ComfyUiBridgeState({
    required this.promptNodeIds,
    required this.resolutionNodeIds,
    required this.paramsNodeIds,
    required this.baseUrl,
  });

  const ComfyUiBridgeState.empty(String baseUrl)
    : this(
        promptNodeIds: const [],
        resolutionNodeIds: const [],
        paramsNodeIds: const [],
        baseUrl: baseUrl,
      );

  bool get canDrive => promptNodeIds.isNotEmpty;

  static ComfyUiBridgeState fromResponses({
    required Map<String, dynamic> prompts,
    required Map<String, dynamic> resolutions,
    required Map<String, dynamic> params,
    required String baseUrl,
  }) {
    List<String> idsOf(Map<String, dynamic> body, String key) {
      final map = asStringMap(body[key]);
      if (map == null) return const [];
      return map.keys.toList(growable: false);
    }

    return ComfyUiBridgeState(
      promptNodeIds: idsOf(prompts, 'prompts'),
      resolutionNodeIds: idsOf(resolutions, 'resolutions'),
      paramsNodeIds: idsOf(params, 'params'),
      baseUrl: baseUrl,
    );
  }
}

/// 旧版 ParamsPanelPT 补丁（Phase 1B 移除）
@immutable
class ComfyUiParamsPatch {
  final String? negative;
  final int? steps;
  final double? cfg;
  final int? seed;
  final double? denoise;
  final String? samplerName;
  final String? scheduler;

  const ComfyUiParamsPatch({
    this.negative,
    this.steps,
    this.cfg,
    this.seed,
    this.denoise,
    this.samplerName,
    this.scheduler,
  });

  bool get isEmpty =>
      negative == null &&
      steps == null &&
      cfg == null &&
      seed == null &&
      denoise == null &&
      samplerName == null &&
      scheduler == null;

  Map<String, dynamic> toJson() => {
    if (negative != null) 'negative': negative,
    if (steps != null) 'steps': steps,
    if (cfg != null) 'cfg': cfg,
    if (seed != null) 'seed': seed,
    if (denoise != null) 'denoise': denoise,
    if (samplerName != null) 'sampler_name': samplerName,
    if (scheduler != null) 'scheduler': scheduler,
  };
}

/// 旧版 AIImageOutput 条目（Phase 1B 移除）
@immutable
class ComfyUiBridgeImage {
  final String? nodeId;
  final String filename;
  final String? absPath;
  final String? previewPath;
  final double time;

  const ComfyUiBridgeImage({
    required this.nodeId,
    required this.filename,
    required this.absPath,
    required this.previewPath,
    required this.time,
  });

  static ComfyUiBridgeImage fromJson(Map<String, dynamic> json) {
    return ComfyUiBridgeImage(
      nodeId: json['node_id'] as String?,
      filename: json['filename'] as String? ?? '',
      absPath: json['abs_path'] as String?,
      previewPath: json['preview_path'] as String?,
      time: readJsonDouble(json, 'time'),
    );
  }
}
