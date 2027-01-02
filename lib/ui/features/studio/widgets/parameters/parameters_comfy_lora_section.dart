import 'dart:async';

import 'package:flutter/material.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/ui/core/context_l10n.dart';
import 'package:novelai_harness/ui/core/theme/app_motion.dart';
import 'package:novelai_harness/ui/core/theme/app_tokens.dart';
import 'package:novelai_harness/ui/core/theme/theme_context_extensions.dart';
import 'package:novelai_harness/ui/core/widgets/app_action_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_dialog_scaffold.dart';
import 'package:novelai_harness/ui/core/widgets/app_icon_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_number_slider.dart';
import 'package:novelai_harness/ui/core/widgets/app_section_header.dart';
import 'package:novelai_harness/ui/core/widgets/app_surface_containers.dart';
import 'package:novelai_harness/ui/core/widgets/app_text_fields.dart';
import 'package:novelai_harness/ui/core/widgets/app_toggle_controls.dart';
import 'package:novelai_harness/ui/core/widgets/app_transitions.dart';
import 'package:novelai_harness/ui/features/studio/view_models/studio_view_model.dart';

String _loraShortName(String name) {
  final sep = name.lastIndexOf(RegExp(r'[/\\]'));
  final base = sep >= 0 && sep + 1 < name.length
      ? name.substring(sep + 1)
      : name;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

/// ComfyUI 动态 LoRA 组合区：
/// 任意工作流零插件叠加多条 LoRA（支持开关、模型/CLIP 双权重调节与 LoRA 组合存取）。
class ParametersComfyLoraSection extends StatelessWidget {
  final StudioViewModel viewModel;

  const ParametersComfyLoraSection({super.key, required this.viewModel});

  Future<void> _showAddLoraDialog(BuildContext context) async {
    final l10n = context.l10n;
    final available = viewModel.comfyUi.optionCatalog?.loras ?? const [];
    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _ComfyLoraPickerDialog(
        title: l10n.comfyLoraAddAction,
        availableLoras: available,
      ),
    );
    if (picked != null && picked.trim().isNotEmpty) {
      await viewModel.comfyUi.addLora(picked.trim());
    }
  }

  Future<void> _showSaveComboDialog(BuildContext context) async {
    final l10n = context.l10n;
    final controller = TextEditingController();
    try {
      final name = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AppDialogScaffold(
          title: l10n.comfyLoraComboSaveAction,
          width: 380,
          minimalChrome: true,
          body: AppTextField(
            controller: controller,
            hintText: l10n.comfyLoraComboNameHint,
            autofocus: true,
            onSubmitted: (v) => Navigator.of(dialogContext).pop(v.trim()),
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
      if (name != null && name.trim().isNotEmpty) {
        await viewModel.comfyUi.saveLoraCombo(name.trim());
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _showLoadComboDialog(BuildContext context) async {
    final l10n = context.l10n;
    final combos = viewModel.comfyUi.loraCombos;
    if (combos.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AppDialogScaffold(
        title: l10n.comfyLoraComboApplyAction,
        width: 420,
        maxHeight: 420,
        minimalChrome: true,
        body: ListView.separated(
          shrinkWrap: true,
          itemCount: combos.length,
          separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xs),
          itemBuilder: (itemContext, index) {
            final combo = combos[index];
            final colors = itemContext.colors;
            return AppSoftContainer(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      onTap: () {
                        unawaited(viewModel.comfyUi.applyLoraCombo(combo.id));
                        Navigator.of(dialogContext).pop();
                      },
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            combo.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            combo.loras
                                .map((l) => _loraShortName(l.name))
                                .join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.delete_outline_rounded,
                    size: 26,
                    iconSize: 15,
                    variant: AppIconButtonVariant.ghost,
                    iconColor: colors.error.withValues(
                      alpha: AppOpacity.mutedHoverStrong,
                    ),
                    tooltip: l10n.delete,
                    onPressed: () {
                      unawaited(viewModel.comfyUi.deleteLoraCombo(combo.id));
                      Navigator.of(dialogContext).pop();
                    },
                  ),
                ],
              ),
            );
          },
        ),
        actions: [
          AppActionButton(
            label: l10n.close,
            variant: AppActionButtonVariant.ghost,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final comfy = viewModel.comfyUi;
    final workflow = comfy.activeWorkflow;

    return AppPanelReveal(
      visible: workflow != null,
      openDuration: AppMotionDurations.fast,
      closeDuration: AppMotionDurations.quick,
      slideOffset: AppMotionDistances.micro,
      enableBlur: false,
      child: workflow == null
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: AppSectionHeader(
                        title: l10n.comfyLoraSectionTitle,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    if (comfy.loraCombos.isNotEmpty)
                      AppIconButton(
                        icon: Icons.bookmarks_outlined,
                        size: 26,
                        iconSize: 15,
                        variant: AppIconButtonVariant.ghost,
                        tooltip: l10n.comfyLoraComboApplyAction,
                        onPressed: () =>
                            unawaited(_showLoadComboDialog(context)),
                      ),
                    if (workflow.loras.isNotEmpty)
                      AppIconButton(
                        icon: Icons.bookmark_add_outlined,
                        size: 26,
                        iconSize: 15,
                        variant: AppIconButtonVariant.ghost,
                        tooltip: l10n.comfyLoraComboSaveAction,
                        onPressed: () =>
                            unawaited(_showSaveComboDialog(context)),
                      ),
                    if (workflow.bindings.supportsDynamicLora)
                      AppIconButton(
                        icon: Icons.add_rounded,
                        size: 26,
                        iconSize: 17,
                        variant: AppIconButtonVariant.ghost,
                        tooltip: l10n.comfyLoraAddAction,
                        onPressed: () => unawaited(_showAddLoraDialog(context)),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                if (!workflow.bindings.supportsDynamicLora)
                  AppSoftContainer(
                    radius: AppRadius.md,
                    child: Text(
                      l10n.comfyLoraNoSourceHint,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  )
                else if (workflow.loras.isEmpty)
                  AppSoftContainer(
                    radius: AppRadius.md,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.comfyLoraEmptyHint,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                        AppActionButton(
                          label: l10n.comfyLoraAddAction,
                          icon: Icons.add_rounded,
                          variant: AppActionButtonVariant.outlined,
                          onPressed: () =>
                              unawaited(_showAddLoraDialog(context)),
                        ),
                      ],
                    ),
                  )
                else
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < workflow.loras.length; i++) ...[
                        if (i > 0) const SizedBox(height: AppSpacing.sm),
                        _ComfyLoraItemCard(
                          entry: workflow.loras[i],
                          showClipStrength:
                              workflow.bindings.clipSourceNodeId != null,
                          onChanged: (updated) =>
                              unawaited(comfy.updateLora(updated)),
                          onRemove: () =>
                              unawaited(comfy.removeLora(workflow.loras[i].id)),
                        ),
                      ],
                    ],
                  ),
              ],
            ),
    );
  }
}

class _ComfyLoraItemCard extends StatelessWidget {
  final ComfyUiLoraEntry entry;
  final bool showClipStrength;
  final ValueChanged<ComfyUiLoraEntry> onChanged;
  final VoidCallback onRemove;

  const _ComfyLoraItemCard({
    required this.entry,
    required this.showClipStrength,
    required this.onChanged,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;

    return AppSoftContainer(
      padding: const EdgeInsets.all(AppSpacing.smMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppSwitch(
                value: entry.enabled,
                width: 34,
                height: 20,
                onChanged: (v) => onChanged(entry.copyWith(enabled: v)),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  _loraShortName(entry.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: entry.enabled
                        ? colors.textPrimary
                        : colors.textMuted,
                  ),
                ),
              ),
              AppIconButton(
                icon: Icons.close_rounded,
                size: 24,
                iconSize: 14,
                variant: AppIconButtonVariant.ghost,
                tooltip: l10n.delete,
                onPressed: onRemove,
              ),
            ],
          ),
          if (entry.enabled) ...[
            const SizedBox(height: AppSpacing.sm),
            AppNumberSlider(
              title: l10n.comfyLoraModelStrength,
              value: entry.strengthModel,
              min: -2.0,
              max: 2.0,
              step: 0.05,
              fractionDigits: 2,
              allowNegativeInput: true,
              uncapInput: true,
              onChanged: (v) => onChanged(entry.copyWith(strengthModel: v)),
            ),
            if (showClipStrength) ...[
              const SizedBox(height: AppSpacing.xsSm),
              AppNumberSlider(
                title: l10n.comfyLoraClipStrength,
                value: entry.strengthClip,
                min: -2.0,
                max: 2.0,
                step: 0.05,
                fractionDigits: 2,
                allowNegativeInput: true,
                uncapInput: true,
                onChanged: (v) => onChanged(entry.copyWith(strengthClip: v)),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _ComfyLoraPickerDialog extends StatefulWidget {
  final String title;
  final List<String> availableLoras;

  const _ComfyLoraPickerDialog({
    required this.title,
    required this.availableLoras,
  });

  @override
  State<_ComfyLoraPickerDialog> createState() => _ComfyLoraPickerDialogState();
}

class _ComfyLoraPickerDialogState extends State<_ComfyLoraPickerDialog> {
  final TextEditingController _queryController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.availableLoras
        : widget.availableLoras
              .where((item) => item.toLowerCase().contains(q))
              .toList(growable: false);

    return AppDialogScaffold(
      title: widget.title,
      width: 440,
      maxHeight: 460,
      minimalChrome: true,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppTextField(
            controller: _queryController,
            hintText: l10n.commonSearchHint,
            autofocus: true,
            onChanged: (v) => setState(() => _query = v),
            onSubmitted: (v) {
              if (filtered.isNotEmpty) {
                Navigator.of(context).pop(filtered.first);
              } else if (v.trim().isNotEmpty) {
                Navigator.of(context).pop(v.trim());
              }
            },
          ),
          const SizedBox(height: AppSpacing.md),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text(
                l10n.comfyLoraNoneAvailable,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: filtered.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AppSpacing.xs),
                itemBuilder: (itemContext, index) {
                  final lora = filtered[index];
                  return InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    onTap: () => Navigator.of(context).pop(lora),
                    child: AppSoftContainer(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      child: Text(
                        lora,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
      actions: [
        AppActionButton(
          label: l10n.cancel,
          variant: AppActionButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        if (_query.trim().isNotEmpty && filtered.isEmpty)
          AppActionButton(
            label: l10n.confirm,
            variant: AppActionButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(_query.trim()),
          ),
      ],
    );
  }
}
