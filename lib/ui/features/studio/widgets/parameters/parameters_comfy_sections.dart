import 'dart:async';

import 'package:flutter/material.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/ui/core/context_l10n.dart';
import 'package:novelai_harness/ui/core/theme/app_motion.dart';
import 'package:novelai_harness/ui/core/theme/app_theme.dart';
import 'package:novelai_harness/ui/core/theme/app_tokens.dart';
import 'package:novelai_harness/ui/core/theme/theme_context_extensions.dart';
import 'package:novelai_harness/ui/core/widgets/app_action_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_async_icon_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_dialog_scaffold.dart';
import 'package:novelai_harness/ui/core/widgets/app_dropdown.dart';
import 'package:novelai_harness/ui/core/widgets/app_icon_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_section_header.dart';
import 'package:novelai_harness/ui/core/widgets/app_surface_containers.dart';
import 'package:novelai_harness/ui/core/widgets/app_text_fields.dart';
import 'package:novelai_harness/ui/core/widgets/app_transitions.dart';
import 'package:novelai_harness/ui/features/studio/view_models/studio_view_model.dart';

String _shortFileName(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return '';
  final sep = trimmed.lastIndexOf(RegExp(r'[/\\]'));
  return sep >= 0 && sep + 1 < trimmed.length
      ? trimmed.substring(sep + 1)
      : trimmed;
}

/// ComfyUI 原生连接与工作流管理卡：
/// 展示服务状态 / GPU 信息、当前工作流模板切换、一键捕获最近运行与导入 PNG/JSON。
class ParametersComfyConnectionCard extends StatelessWidget {
  final StudioViewModel viewModel;

  const ParametersComfyConnectionCard({super.key, required this.viewModel});

  Future<void> _showRenameDialog(
    BuildContext context,
    ComfyUiWorkflowPreset workflow,
  ) async {
    final l10n = context.l10n;
    final controller = TextEditingController(text: workflow.name);
    try {
      final result = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AppDialogScaffold(
          title: l10n.comfyRenameWorkflowTitle,
          width: 380,
          minimalChrome: true,
          body: AppTextField(
            controller: controller,
            autofocus: true,
            onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
          ),
          actions: [
            AppActionButton(
              label: l10n.cancel,
              variant: AppActionButtonVariant.ghost,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
            AppActionButton(
              label: l10n.confirm,
              variant: AppActionButtonVariant.primary,
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
            ),
          ],
        ),
      );
      if (result != null && result.trim().isNotEmpty) {
        await viewModel.comfyUi.renameWorkflow(workflow.id, result.trim());
      }
    } finally {
      controller.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final comfy = viewModel.comfyUi;
    final status = comfy.connectionStatus;
    final serverInfo = comfy.serverInfo;
    final workflows = comfy.workflows;
    final activeWorkflow = comfy.activeWorkflow;

    final statusColor = switch (status) {
      ComfyUiConnectionStatus.connected => colors.success,
      ComfyUiConnectionStatus.connecting => colors.warning,
      ComfyUiConnectionStatus.disconnected => colors.error,
    };
    final statusText = switch (status) {
      ComfyUiConnectionStatus.connected => l10n.comfyStatusConnected,
      ComfyUiConnectionStatus.connecting => l10n.comfyStatusConnecting,
      ComfyUiConnectionStatus.disconnected => l10n.comfyStatusDisconnected,
    };

    final serverDetail = serverInfo == null
        ? null
        : [
            if (serverInfo.comfyUiVersion != null &&
                serverInfo.comfyUiVersion!.isNotEmpty)
              'v${serverInfo.comfyUiVersion}',
            if (serverInfo.deviceName != null &&
                serverInfo.deviceName!.isNotEmpty)
              serverInfo.deviceName!,
          ].join(' · ');

    return AppCardResize(
      alignment: Alignment.topLeft,
      child: AppSoftContainer(
        padding: const EdgeInsets.all(AppSpacing.mdLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AnimatedContainer(
                  duration: AppMotion.resolveDuration(
                    context,
                    AppMotionDurations.quick,
                  ),
                  curve: AppMotionCurves.smoothOut,
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: statusColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: AppTextSwap(
                    text: statusText,
                    enableBlur: false,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                AppAsyncIconButton(
                  isLoading: status == ComfyUiConnectionStatus.connecting,
                  icon: Icons.refresh_rounded,
                  size: 26,
                  iconSize: 16,
                  variant: AppIconButtonVariant.ghost,
                  tooltip: l10n.dockRefreshTooltip,
                  onPressed: comfy.refreshStatus,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              viewModel.config.comfyUiBaseUrl,
              style: TextStyle(
                fontSize: 12,
                fontFamily: AppTheme.monoFontFamily,
                fontFamilyFallback: AppTheme.monoFontFamilyFallback,
                color: colors.textSecondary,
              ),
            ),
            if (status == ComfyUiConnectionStatus.connected &&
                serverDetail != null &&
                serverDetail.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                serverDetail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: colors.textMuted),
              ),
            ] else if (status == ComfyUiConnectionStatus.disconnected &&
                comfy.lastError != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                comfy.lastError!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: colors.error),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Divider(height: 1, color: colors.borderSubtle),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: AppSectionHeader(
                    title: l10n.comfyWorkflowSectionTitle,
                    padding: EdgeInsets.zero,
                  ),
                ),
                if (activeWorkflow != null) ...[
                  Text(
                    l10n.comfyWorkflowNodeSummary(
                      activeWorkflow.apiGraph.length,
                    ),
                    style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  AppIconButton(
                    icon: Icons.edit_outlined,
                    size: 24,
                    iconSize: 14,
                    variant: AppIconButtonVariant.ghost,
                    tooltip: l10n.comfyRenameWorkflowTitle,
                    onPressed: () =>
                        unawaited(_showRenameDialog(context, activeWorkflow)),
                  ),
                  AppIconButton(
                    icon: Icons.delete_outline_rounded,
                    size: 24,
                    iconSize: 14,
                    variant: AppIconButtonVariant.ghost,
                    iconColor: colors.error.withValues(
                      alpha: AppOpacity.mutedHoverStrong,
                    ),
                    tooltip: l10n.comfyDeleteWorkflowTooltip,
                    onPressed: () =>
                        unawaited(comfy.deleteWorkflow(activeWorkflow.id)),
                  ),
                ],
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (activeWorkflow != null) ...[
              AppDropdown<String>.simple(
                value: activeWorkflow.id,
                items: [for (final w in workflows) w.id],
                labelOf: (id) {
                  for (final w in workflows) {
                    if (w.id == id) return w.name;
                  }
                  return id;
                },
                iconOf: (_) => Icons.account_tree_outlined,
                onChanged: (id) => unawaited(comfy.selectWorkflow(id)),
              ),
              const SizedBox(height: AppSpacing.sm),
            ] else ...[
              Text(
                l10n.comfyWorkflowEmptyHint,
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                AppActionButton(
                  label: l10n.comfyCaptureLatestAction,
                  icon: Icons.sync_rounded,
                  variant: AppActionButtonVariant.outlined,
                  isLoading: comfy.isCapturingWorkflow,
                  onPressed: comfy.isCapturingWorkflow
                      ? null
                      : () => unawaited(comfy.captureLatestWorkflow()),
                ),
                AppActionButton(
                  label: l10n.comfyImportWorkflowAction,
                  icon: Icons.file_upload_outlined,
                  variant: AppActionButtonVariant.outlined,
                  isLoading: comfy.isImportingWorkflow,
                  onPressed: comfy.isImportingWorkflow
                      ? null
                      : () => unawaited(comfy.importWorkflowFromPicker()),
                ),
                AppActionButton(
                  label: l10n.comfyOpenBlueprintAction,
                  icon: Icons.account_tree_outlined,
                  variant: comfy.isViewingWorkflowCanvas
                      ? AppActionButtonVariant.primary
                      : AppActionButtonVariant.outlined,
                  onPressed: activeWorkflow == null
                      ? null
                      : comfy.toggleWorkflowCanvas,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// ComfyUI 动态模型组件区：
/// 依据当前工作流的加载器节点自动露出 Checkpoint / UNET / Text Encoder / VAE 下拉选择器。
class ParametersComfyModelSection extends StatelessWidget {
  final StudioViewModel viewModel;

  const ParametersComfyModelSection({super.key, required this.viewModel});

  IconData _iconForKind(ComfyUiModelComponentKind kind) => switch (kind) {
    ComfyUiModelComponentKind.checkpoint => Icons.auto_awesome_mosaic_outlined,
    ComfyUiModelComponentKind.unet => Icons.memory_rounded,
    ComfyUiModelComponentKind.clip => Icons.text_fields_rounded,
    ComfyUiModelComponentKind.vae => Icons.gradient_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final comfy = viewModel.comfyUi;
    final workflow = comfy.activeWorkflow;
    final slots = comfy.activeModelComponents;
    final hasSlots = workflow != null && slots.isNotEmpty;

    return AppPanelReveal(
      visible: hasSlots,
      openDuration: AppMotionDurations.fast,
      closeDuration: AppMotionDurations.quick,
      slideOffset: AppMotionDistances.micro,
      enableBlur: false,
      child: hasSlots
          ? Padding(
              padding: const EdgeInsets.only(top: AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppSectionHeader(
                    title: l10n.comfyModelsSectionTitle,
                    padding: EdgeInsets.zero,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  for (var i = 0; i < slots.length; i++) ...[
                    if (i > 0) const SizedBox(height: AppSpacing.sm),
                    _buildSlotDropdown(context, workflow, slots[i]),
                  ],
                ],
              ),
            )
          : const SizedBox.shrink(),
    );
  }

  Widget _buildSlotDropdown(
    BuildContext context,
    ComfyUiWorkflowPreset workflow,
    ComfyUiModelComponentSlot slot,
  ) {
    final l10n = context.l10n;
    final colors = context.colors;
    final comfy = viewModel.comfyUi;
    final currentOverride = workflow.modelOverrides[slot.overrideKey] ?? '';
    final serverOptions =
        comfy.optionCatalog?.optionsFor(slot.classType, slot.field) ?? const [];
    final items = <String>[
      '',
      ...serverOptions,
      if (currentOverride.isNotEmpty &&
          !serverOptions.contains(currentOverride))
        currentOverride,
    ];
    final defaultShort = _shortFileName(slot.defaultValue);
    final followLabel = defaultShort.isEmpty
        ? l10n.comfyFollowWorkflow
        : '${l10n.comfyFollowWorkflow} ($defaultShort)';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          slot.label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        AppDropdown<String>.simple(
          value: currentOverride,
          items: items,
          labelOf: (v) => v.isEmpty ? followLabel : _shortFileName(v),
          iconOf: (_) => _iconForKind(slot.kind),
          onChanged: (v) =>
              unawaited(comfy.setModelOverride(slot.overrideKey, v)),
        ),
      ],
    );
  }
}

/// ComfyUI 模式采样区块：采样器与调度器两栏下拉。
///
/// 可选项实时来自服务器 `/object_info/KSampler` (连接成功后自动拉取)；
/// 首项「跟随工作流」表示保留工作流节点自身的设置。
class ParametersComfySamplingSection extends StatelessWidget {
  final StudioViewModel viewModel;

  const ParametersComfySamplingSection({super.key, required this.viewModel});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final catalog = viewModel.comfyUi.optionCatalog;
    final hasCatalog =
        catalog != null &&
        (catalog.samplers.isNotEmpty || catalog.schedulers.isNotEmpty);

    return AppCardResize(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppPanelReveal(
            visible: !hasCatalog,
            openDuration: AppMotionDurations.fast,
            closeDuration: AppMotionDurations.quick,
            slideOffset: AppMotionDistances.micro,
            enableBlur: false,
            child: AppSoftContainer(
              radius: AppRadius.md,
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, size: 14, color: colors.textMuted),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      l10n.comfyOptionsPendingHint,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          AppPanelReveal(
            visible: hasCatalog,
            openDuration: AppMotionDurations.fast,
            closeDuration: AppMotionDurations.quick,
            slideOffset: AppMotionDistances.micro,
            enableBlur: false,
            child: hasCatalog
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppSectionHeader(
                              title: l10n.paramsSectionSampler,
                              padding: EdgeInsets.zero,
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            AppDropdown<String>.simple(
                              value: viewModel.comfyUi.sampler,
                              items: ['', ...catalog.samplers],
                              labelOf: (v) =>
                                  v.isEmpty ? l10n.comfyFollowWorkflow : v,
                              iconOf: (_) => Icons.tune_rounded,
                              onChanged: viewModel.comfyUi.setSampler,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppSectionHeader(
                              title: l10n.comfySchedulerLabel,
                              padding: EdgeInsets.zero,
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            AppDropdown<String>.simple(
                              value: viewModel.comfyUi.scheduler,
                              items: ['', ...catalog.schedulers],
                              labelOf: (v) =>
                                  v.isEmpty ? l10n.comfyFollowWorkflow : v,
                              iconOf: (_) => Icons.graphic_eq_rounded,
                              onChanged: viewModel.comfyUi.setScheduler,
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
