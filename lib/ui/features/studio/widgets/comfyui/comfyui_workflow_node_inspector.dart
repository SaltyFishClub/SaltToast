import 'dart:async';

import 'package:flutter/material.dart';
import 'package:novelai_harness/core/utils/json_read_helpers.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/ui/core/context_l10n.dart';
import 'package:novelai_harness/ui/core/theme/app_theme.dart';
import 'package:novelai_harness/ui/core/theme/app_tokens.dart';
import 'package:novelai_harness/ui/core/theme/theme_context_extensions.dart';
import 'package:novelai_harness/ui/core/widgets/app_action_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_badge.dart';
import 'package:novelai_harness/ui/core/widgets/app_dropdown.dart';
import 'package:novelai_harness/ui/core/widgets/app_icon_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_section_header.dart';
import 'package:novelai_harness/ui/core/widgets/app_surface_containers.dart';
import 'package:novelai_harness/ui/core/widgets/app_text_fields.dart';
import 'package:novelai_harness/ui/core/widgets/app_toggle_controls.dart';
import 'package:novelai_harness/ui/features/studio/view_models/studio_view_model.dart';

bool _isNodeLinkValue(Object? raw) =>
    raw is List<Object?> &&
    raw.length == 2 &&
    (raw[0] is String || raw[0] is int) &&
    raw[1] is num;

const List<String> _kPromptFieldCandidates = [
  'text',
  'prompt',
  'clip_l',
  't5xxl',
  'positive',
  'string',
  'value',
];

/// 工作流画布节点检视浮卡：
/// 点击任意节点后弹出，支持一键绑定/解绑核心能力槽位（正负向提示词 / 分辨率 / 采样器）
/// 以及原地编辑节点标量参数（下拉 / 开关 / 文本与数值）。
class ComfyUiWorkflowNodeInspector extends StatefulWidget {
  final StudioViewModel viewModel;
  final ComfyUiWorkflowPreset workflow;
  final String nodeId;
  final VoidCallback onClose;

  const ComfyUiWorkflowNodeInspector({
    super.key,
    required this.viewModel,
    required this.workflow,
    required this.nodeId,
    required this.onClose,
  });

  @override
  State<ComfyUiWorkflowNodeInspector> createState() =>
      _ComfyUiWorkflowNodeInspectorState();
}

class _ComfyUiWorkflowNodeInspectorState
    extends State<ComfyUiWorkflowNodeInspector> {
  final Map<String, TextEditingController> _controllers = {};

  @override
  void didUpdateWidget(covariant ComfyUiWorkflowNodeInspector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nodeId != widget.nodeId ||
        oldWidget.workflow.id != widget.workflow.id) {
      _disposeControllers();
    }
  }

  void _disposeControllers() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  TextEditingController _controllerFor(String field, String currentText) {
    final existing = _controllers[field];
    if (existing != null) {
      if (existing.text != currentText) {
        existing.text = currentText;
      }
      return existing;
    }
    return _controllers[field] = TextEditingController(text: currentText);
  }

  String? _detectPromptField(Map<String, dynamic> inputs) {
    for (final candidate in _kPromptFieldCandidates) {
      if (inputs[candidate] is String) return candidate;
    }
    return null;
  }

  bool _hasResolutionInputs(Map<String, dynamic> inputs) =>
      inputs['width'] is num && inputs['height'] is num;

  bool _hasSamplerInputs(String classType, Map<String, dynamic> inputs) =>
      classType.contains('KSampler') ||
      classType.contains('SamplerCustom') ||
      inputs.containsKey('steps') ||
      inputs.containsKey('cfg') ||
      inputs.containsKey('sampler_name') ||
      inputs.containsKey('seed') ||
      inputs.containsKey('noise_seed');

  ComfyUiSlotRef? _slotIfScalar(
    Map<String, dynamic> inputs,
    List<String> keys,
  ) {
    for (final key in keys) {
      if (inputs.containsKey(key) && !_isNodeLinkValue(inputs[key])) {
        return ComfyUiSlotRef(nodeId: widget.nodeId, field: key);
      }
    }
    return null;
  }

  Future<void> _togglePositiveBinding(String field) async {
    final bindings = widget.workflow.bindings;
    final ref = ComfyUiSlotRef(nodeId: widget.nodeId, field: field);
    final isCurrent = bindings.positivePrompt == ref;
    final next = isCurrent
        ? bindings.copyWith(clearPositivePrompt: true)
        : bindings.copyWith(
            positivePrompt: ref,
            clearNegativePrompt: bindings.negativePrompt == ref,
          );
    await widget.viewModel.comfyUi.updateActiveBindings(next);
  }

  Future<void> _toggleNegativeBinding(String field) async {
    final bindings = widget.workflow.bindings;
    final ref = ComfyUiSlotRef(nodeId: widget.nodeId, field: field);
    final isCurrent = bindings.negativePrompt == ref;
    final next = isCurrent
        ? bindings.copyWith(clearNegativePrompt: true)
        : bindings.copyWith(
            negativePrompt: ref,
            clearPositivePrompt: bindings.positivePrompt == ref,
          );
    await widget.viewModel.comfyUi.updateActiveBindings(next);
  }

  Future<void> _toggleResolutionBinding() async {
    final bindings = widget.workflow.bindings;
    final isCurrent = bindings.resolutionNodeId == widget.nodeId;
    final next = isCurrent
        ? bindings.copyWith(clearResolutionNodeId: true)
        : bindings.copyWith(resolutionNodeId: widget.nodeId);
    await widget.viewModel.comfyUi.updateActiveBindings(next);
  }

  Future<void> _toggleSamplerBinding(Map<String, dynamic> inputs) async {
    final bindings = widget.workflow.bindings;
    final isCurrent = bindings.samplerNodeId == widget.nodeId;
    if (isCurrent) {
      await widget.viewModel.comfyUi.updateActiveBindings(
        bindings.copyWith(clearSamplerNodeId: true),
      );
      return;
    }
    final next = bindings.copyWith(
      samplerNodeId: widget.nodeId,
      stepsSlot: _slotIfScalar(inputs, const ['steps']),
      cfgSlot: _slotIfScalar(inputs, const ['cfg', 'guidance']),
      seedSlot: _slotIfScalar(inputs, const ['seed', 'noise_seed']),
      samplerNameSlot: _slotIfScalar(inputs, const ['sampler_name']),
      schedulerSlot: _slotIfScalar(inputs, const ['scheduler']),
      denoiseSlot: _slotIfScalar(inputs, const ['denoise']),
    );
    await widget.viewModel.comfyUi.updateActiveBindings(next);
  }

  Future<void> _commitScalarText(
    String field,
    Object? originalValue,
    String rawText,
  ) async {
    final key = '${widget.nodeId}::$field';
    if (originalValue is int) {
      final parsed = int.tryParse(rawText.trim());
      if (parsed != null) {
        await widget.viewModel.comfyUi.setScalarOverride(key, parsed);
      }
      return;
    }
    if (originalValue is double) {
      final parsed = double.tryParse(rawText.trim());
      if (parsed != null) {
        await widget.viewModel.comfyUi.setScalarOverride(key, parsed);
      }
      return;
    }
    await widget.viewModel.comfyUi.setScalarOverride(key, rawText);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final comfy = widget.viewModel.comfyUi;
    final workflow = widget.workflow;
    final node = workflow.apiGraph[widget.nodeId];
    if (node == null) return const SizedBox.shrink();

    final classType = node['class_type'] as String? ?? '';
    final inputs = asStringMap(node['inputs']) ?? const <String, dynamic>{};
    final layout = workflow.nodeLayouts[widget.nodeId];
    final title = (layout?.title?.trim().isNotEmpty ?? false)
        ? layout!.title!.trim()
        : classType;
    final bindings = workflow.bindings;
    final promptField = _detectPromptField(inputs);
    final hasResolution = _hasResolutionInputs(inputs);
    final hasSampler = _hasSamplerInputs(classType, inputs);
    final hasError = comfy.errorNodeId == widget.nodeId;

    final scalarFields = [
      for (final entry in inputs.entries)
        if (!_isNodeLinkValue(entry.value)) entry,
    ];

    final modelComponentKeys = {
      for (final slot in comfy.activeModelComponents) slot.overrideKey,
    };

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.cardBackground,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: colors.borderDefault),
        boxShadow: context.shadowElevated,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 330, maxHeight: 540),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.mdLg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AppBadge(
                    label: '#${widget.nodeId}',
                    shape: AppBadgeShape.rounded,
                    variant: AppBadgeVariant.primary,
                    fontSize: 10.5,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                          ),
                        ),
                        if (title != classType)
                          Text(
                            classType,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              color: colors.textMuted,
                            ),
                          ),
                      ],
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.close_rounded,
                    size: 26,
                    iconSize: 16,
                    variant: AppIconButtonVariant.ghost,
                    tooltip: l10n.close,
                    onPressed: widget.onClose,
                  ),
                ],
              ),
              if (hasError &&
                  comfy.errorNodeMessage != null &&
                  comfy.errorNodeMessage!.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                AppSoftContainer(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  child: Text(
                    comfy.errorNodeMessage!,
                    style: TextStyle(fontSize: 12, color: colors.error),
                  ),
                ),
              ],
              if (promptField != null || hasResolution || hasSampler) ...[
                const SizedBox(height: AppSpacing.md),
                AppSectionHeader(
                  title: l10n.comfyCanvasBindingsTitle,
                  padding: EdgeInsets.zero,
                ),
                const SizedBox(height: AppSpacing.xsSm),
                Wrap(
                  spacing: AppSpacing.xsSm,
                  runSpacing: AppSpacing.xsSm,
                  children: [
                    if (promptField != null) ...[
                      AppActionButton(
                        label: l10n.comfyCanvasSlotPositive,
                        icon: Icons.text_fields_rounded,
                        variant:
                            bindings.positivePrompt?.nodeId == widget.nodeId
                            ? AppActionButtonVariant.primary
                            : AppActionButtonVariant.outlined,
                        onPressed: () =>
                            unawaited(_togglePositiveBinding(promptField)),
                      ),
                      AppActionButton(
                        label: l10n.comfyCanvasSlotNegative,
                        icon: Icons.block_rounded,
                        variant:
                            bindings.negativePrompt?.nodeId == widget.nodeId
                            ? AppActionButtonVariant.primary
                            : AppActionButtonVariant.outlined,
                        onPressed: () =>
                            unawaited(_toggleNegativeBinding(promptField)),
                      ),
                    ],
                    if (hasResolution)
                      AppActionButton(
                        label: l10n.comfyCanvasSlotResolution,
                        icon: Icons.aspect_ratio_rounded,
                        variant: bindings.resolutionNodeId == widget.nodeId
                            ? AppActionButtonVariant.primary
                            : AppActionButtonVariant.outlined,
                        onPressed: () => unawaited(_toggleResolutionBinding()),
                      ),
                    if (hasSampler)
                      AppActionButton(
                        label: l10n.comfyCanvasSlotSampler,
                        icon: Icons.tune_rounded,
                        variant: bindings.samplerNodeId == widget.nodeId
                            ? AppActionButtonVariant.primary
                            : AppActionButtonVariant.outlined,
                        onPressed: () =>
                            unawaited(_toggleSamplerBinding(inputs)),
                      ),
                  ],
                ),
              ],
              if (scalarFields.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.md),
                AppSectionHeader(
                  title: l10n.comfyCanvasInputsTitle,
                  padding: EdgeInsets.zero,
                ),
                const SizedBox(height: AppSpacing.xsSm),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: scalarFields.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (itemContext, index) {
                      final entry = scalarFields[index];
                      return _buildScalarFieldRow(
                        itemContext,
                        classType: classType,
                        field: entry.key,
                        defaultValue: entry.value,
                        isModelSlot: modelComponentKeys.contains(
                          '${widget.nodeId}::${entry.key}',
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildScalarFieldRow(
    BuildContext context, {
    required String classType,
    required String field,
    required Object? defaultValue,
    required bool isModelSlot,
  }) {
    final colors = context.colors;
    final l10n = context.l10n;
    final comfy = widget.viewModel.comfyUi;
    final workflow = widget.workflow;
    final compositeKey = '${widget.nodeId}::$field';

    final isOverridden = isModelSlot
        ? (workflow.modelOverrides[compositeKey]?.isNotEmpty ?? false)
        : workflow.scalarOverrides.containsKey(compositeKey);
    final effectiveValue = isModelSlot
        ? (workflow.modelOverrides[compositeKey]?.isNotEmpty ?? false
              ? workflow.modelOverrides[compositeKey]
              : defaultValue)
        : (workflow.scalarOverrides.containsKey(compositeKey)
              ? workflow.scalarOverrides[compositeKey]
              : defaultValue);

    final comboOptions =
        comfy.optionCatalog?.optionsFor(classType, field) ?? const [];

    Widget editor;
    if (effectiveValue is bool) {
      editor = Align(
        alignment: Alignment.centerLeft,
        child: AppSwitch(
          value: effectiveValue,
          onChanged: (v) => unawaited(comfy.setScalarOverride(compositeKey, v)),
        ),
      );
    } else if (comboOptions.isNotEmpty && effectiveValue is String) {
      final items = [
        ...comboOptions,
        if (!comboOptions.contains(effectiveValue)) effectiveValue,
      ];
      editor = AppDropdown<String>.simple(
        value: effectiveValue,
        items: items,
        labelOf: (v) => v,
        onChanged: (v) {
          if (isModelSlot) {
            unawaited(comfy.setModelOverride(compositeKey, v));
          } else {
            unawaited(comfy.setScalarOverride(compositeKey, v));
          }
        },
      );
    } else {
      final textStr = effectiveValue?.toString() ?? '';
      final controller = _controllerFor(field, textStr);
      editor = AppTextField(
        controller: controller,
        monospace: defaultValue is num,
        onSubmitted: (v) =>
            unawaited(_commitScalarText(field, defaultValue, v)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                field,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.monoStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: isOverridden ? colors.primary : colors.textSecondary,
                ),
              ),
            ),
            if (isOverridden)
              AppIconButton(
                icon: Icons.restart_alt_rounded,
                size: 22,
                iconSize: 14,
                variant: AppIconButtonVariant.ghost,
                tooltip: l10n.comfyCanvasResetOverrideTooltip,
                onPressed: () {
                  if (isModelSlot) {
                    unawaited(comfy.setModelOverride(compositeKey, ''));
                  } else {
                    unawaited(comfy.setScalarOverride(compositeKey, null));
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        editor,
      ],
    );
  }
}
