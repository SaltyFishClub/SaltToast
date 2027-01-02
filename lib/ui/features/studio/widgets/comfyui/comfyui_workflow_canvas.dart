import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:novelai_harness/core/utils/json_read_helpers.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/ui/core/context_l10n.dart';
import 'package:novelai_harness/ui/core/theme/app_motion.dart';
import 'package:novelai_harness/ui/core/theme/app_theme.dart';
import 'package:novelai_harness/ui/core/theme/app_tokens.dart';
import 'package:novelai_harness/ui/core/theme/theme_context_extensions.dart';
import 'package:novelai_harness/ui/core/widgets/app_action_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_badge.dart';
import 'package:novelai_harness/ui/core/widgets/app_empty_state.dart';
import 'package:novelai_harness/ui/core/widgets/app_icon_button.dart';
import 'package:novelai_harness/ui/core/widgets/app_progress_bar.dart';
import 'package:novelai_harness/ui/core/widgets/board_dot_grid_painter.dart';
import 'package:novelai_harness/ui/features/studio/view_models/studio_view_model.dart';
import 'package:novelai_harness/ui/features/studio/widgets/comfyui/comfyui_workflow_node_inspector.dart';

bool _isLinkInput(Object? raw) =>
    raw is List<Object?> &&
    raw.length == 2 &&
    (raw[0] is String || raw[0] is int) &&
    raw[1] is num;

/// ComfyUI 交互式工作流画布（Workflow Blueprint Canvas）：
/// - 复用点阵背景与平滑平移缩放视口，按原始 `extra_pnginfo.workflow` 坐标（或自动分层布局）渲染全部可执行节点与贝塞尔连线；
/// - 点击任意节点弹出轻量检视浮卡，一键重绑槽位（正向/负向/分辨率/采样器）或原地修改标量参数；
/// - 跑图期间联动 WebSocket `/ws` 实时高亮正在执行的节点（附步数进度条）、命中缓存节点与报错节点。
class ComfyUiWorkflowCanvas extends StatefulWidget {
  final StudioViewModel viewModel;

  const ComfyUiWorkflowCanvas({super.key, required this.viewModel});

  @override
  State<ComfyUiWorkflowCanvas> createState() => _ComfyUiWorkflowCanvasState();
}

class _ComfyUiWorkflowCanvasState extends State<ComfyUiWorkflowCanvas> {
  final TransformationController _transformController =
      TransformationController();
  String? _selectedNodeId;
  String? _lastFittedWorkflowId;
  Size _viewportSize = Size.zero;

  @override
  void dispose() {
    _transformController.dispose();
    super.dispose();
  }

  Rect _computeGraphBounds(ComfyUiWorkflowPreset workflow) {
    if (workflow.nodeLayouts.isEmpty) {
      return const Rect.fromLTWH(0, 0, 1200, 800);
    }
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final l in workflow.nodeLayouts.values) {
      if (l.x < minX) minX = l.x;
      if (l.y < minY) minY = l.y;
      if (l.x + l.width > maxX) maxX = l.x + l.width;
      if (l.y + l.height > maxY) maxY = l.y + l.height;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  void _fitToView(ComfyUiWorkflowPreset workflow, Size viewport) {
    if (viewport.isEmpty) return;
    final bounds = _computeGraphBounds(workflow);
    const margin = 96.0;
    final availW = math.max(120.0, viewport.width - margin * 2);
    final availH = math.max(120.0, viewport.height - margin * 2);
    final scale = math
        .min(
          availW / math.max(1.0, bounds.width),
          availH / math.max(1.0, bounds.height),
        )
        .clamp(0.2, 1.1);
    final tx =
        (viewport.width - bounds.width * scale) / 2 - bounds.left * scale;
    final ty =
        (viewport.height - bounds.height * scale) / 2 - bounds.top * scale;
    _transformController.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final comfy = widget.viewModel.comfyUi;

    return ListenableBuilder(
      listenable: comfy,
      builder: (context, _) {
        final workflow = comfy.activeWorkflow;
        if (workflow == null) {
          return _buildEmptyState(context);
        }

        if (_selectedNodeId != null &&
            !workflow.apiGraph.containsKey(_selectedNodeId)) {
          _selectedNodeId = null;
        }

        final bounds = _computeGraphBounds(workflow);
        final canvasSize = math.max(
          2400.0,
          math.max(bounds.right, bounds.bottom) + 600.0,
        );
        final edges = comfy.activeWorkflowEdges;
        final modelNodeIds = {
          for (final slot in comfy.activeModelComponents) slot.nodeId,
        };

        return LayoutBuilder(
          builder: (context, constraints) {
            final viewport = constraints.biggest;
            _viewportSize = viewport;
            if (_lastFittedWorkflowId != workflow.id && !viewport.isEmpty) {
              _lastFittedWorkflowId = workflow.id;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  _fitToView(workflow, _viewportSize);
                }
              });
            }

            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. 视口级点阵网格背景
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: BoardDotGridPainter(
                        dotColor: colors.borderDefault.withValues(
                          alpha: AppOpacity.borderActive,
                        ),
                        transformListenable: _transformController,
                        canvasSize: canvasSize,
                      ),
                    ),
                  ),
                ),

                // 2. 可平移缩放的工作流节点图
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () {
                      if (_selectedNodeId != null) {
                        setState(() => _selectedNodeId = null);
                      }
                    },
                    child: InteractiveViewer(
                      transformationController: _transformController,
                      constrained: false,
                      boundaryMargin: const EdgeInsets.all(double.infinity),
                      minScale: 0.15,
                      maxScale: 2.2,
                      child: SizedBox(
                        width: canvasSize,
                        height: canvasSize,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // 贝塞尔连线底层
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomPaint(
                                  painter: _ComfyWorkflowEdgesPainter(
                                    layouts: workflow.nodeLayouts,
                                    edges: edges,
                                    selectedNodeId: _selectedNodeId,
                                    executingNodeId: comfy.executingNodeId,
                                    defaultColor: colors.borderDefault
                                        .withValues(
                                          alpha: AppOpacity.mutedHoverStrong,
                                        ),
                                    activeColor: colors.primary,
                                  ),
                                ),
                              ),
                            ),

                            // 节点卡片层
                            for (final entry in workflow.apiGraph.entries)
                              if (workflow.nodeLayouts[entry.key]
                                  case final ComfyUiNodeLayout layout)
                                Positioned(
                                  left: layout.x,
                                  top: layout.y,
                                  width: layout.width,
                                  child: _ComfyWorkflowNodeCard(
                                    nodeId: entry.key,
                                    nodeData: entry.value,
                                    layout: layout,
                                    workflow: workflow,
                                    isSelected: _selectedNodeId == entry.key,
                                    isExecuting:
                                        comfy.executingNodeId == entry.key,
                                    executingStep: comfy.executingNodeStep,
                                    executingMaxSteps:
                                        comfy.executingNodeMaxSteps,
                                    isCached: comfy.cachedNodeIds.contains(
                                      entry.key,
                                    ),
                                    isError: comfy.errorNodeId == entry.key,
                                    isModelComponent: modelNodeIds.contains(
                                      entry.key,
                                    ),
                                    onTap: () {
                                      setState(() {
                                        _selectedNodeId =
                                            _selectedNodeId == entry.key
                                            ? null
                                            : entry.key;
                                      });
                                    },
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // 3. 顶部悬浮工作流工具栏
                Positioned(
                  top: AppSpacing.lg,
                  left: AppSpacing.lg,
                  right: AppSpacing.lg,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: _buildFloatingToolbar(
                      context,
                      workflow: workflow,
                      onFitView: () => _fitToView(workflow, _viewportSize),
                    ),
                  ),
                ),

                // 4. 节点检视与槽位绑定浮卡
                if (_selectedNodeId != null)
                  Positioned(
                    top: AppSpacing.xxl + AppSpacing.xl,
                    right: AppSpacing.lg,
                    bottom: AppSpacing.lg,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: ComfyUiWorkflowNodeInspector(
                        viewModel: widget.viewModel,
                        workflow: workflow,
                        nodeId: _selectedNodeId!,
                        onClose: () => setState(() => _selectedNodeId = null),
                      ),
                    ),
                  ),

                // 5. 底部报错条（若当前有节点执行错误）
                if (comfy.errorNodeId != null &&
                    comfy.errorNodeMessage != null &&
                    comfy.errorNodeMessage!.isNotEmpty)
                  Positioned(
                    left: AppSpacing.lg,
                    right: AppSpacing.lg,
                    bottom: AppSpacing.lg,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.cardBackground,
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                          border: Border.all(color: colors.error),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.mdLg,
                            vertical: AppSpacing.sm,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 16,
                                color: colors.error,
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Flexible(
                                child: Text(
                                  '#${comfy.errorNodeId} ${l10n.comfyCanvasErrorBadge}: ${comfy.errorNodeMessage}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.error,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildFloatingToolbar(
    BuildContext context, {
    required ComfyUiWorkflowPreset workflow,
    required VoidCallback onFitView,
  }) {
    final colors = context.colors;
    final l10n = context.l10n;
    final comfy = widget.viewModel.comfyUi;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.cardBackground,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.borderDefault),
        boxShadow: context.shadowSubtle,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xsSm,
        ),
        child: Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(Icons.account_tree_outlined, size: 16, color: colors.primary),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                workflow.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
            ),
            Text(
              l10n.comfyWorkflowNodeSummary(workflow.apiGraph.length),
              style: TextStyle(fontSize: 11.5, color: colors.textMuted),
            ),
            AppIconButton(
              icon: Icons.sync_rounded,
              size: 28,
              iconSize: 15,
              variant: AppIconButtonVariant.ghost,
              tooltip: l10n.comfyCaptureLatestAction,
              onPressed: comfy.isCapturingWorkflow
                  ? null
                  : () => unawaited(comfy.captureLatestWorkflow()),
            ),
            AppIconButton(
              icon: Icons.center_focus_strong_rounded,
              size: 28,
              iconSize: 15,
              variant: AppIconButtonVariant.ghost,
              tooltip: l10n.comfyCanvasFitViewTooltip,
              onPressed: onFitView,
            ),
            AppActionButton(
              label: l10n.comfyCanvasExitAction,
              icon: Icons.close_rounded,
              variant: AppActionButtonVariant.ghost,
              onPressed: comfy.closeWorkflowCanvas,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final l10n = context.l10n;
    final comfy = widget.viewModel.comfyUi;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppEmptyState(
              icon: Icons.account_tree_outlined,
              title: l10n.comfyWorkflowSectionTitle,
              description: l10n.comfyWorkflowEmptyHint,
            ),
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              alignment: WrapAlignment.center,
              children: [
                AppActionButton(
                  label: l10n.comfyCaptureLatestAction,
                  icon: Icons.sync_rounded,
                  variant: AppActionButtonVariant.primary,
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
                  label: l10n.comfyCanvasExitAction,
                  variant: AppActionButtonVariant.ghost,
                  onPressed: comfy.closeWorkflowCanvas,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ComfyWorkflowNodeCard extends StatelessWidget {
  final String nodeId;
  final Map<String, dynamic> nodeData;
  final ComfyUiNodeLayout layout;
  final ComfyUiWorkflowPreset workflow;
  final bool isSelected;
  final bool isExecuting;
  final int executingStep;
  final int executingMaxSteps;
  final bool isCached;
  final bool isError;
  final bool isModelComponent;
  final VoidCallback onTap;

  const _ComfyWorkflowNodeCard({
    required this.nodeId,
    required this.nodeData,
    required this.layout,
    required this.workflow,
    required this.isSelected,
    required this.isExecuting,
    required this.executingStep,
    required this.executingMaxSteps,
    required this.isCached,
    required this.isError,
    required this.isModelComponent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final classType = nodeData['class_type'] as String? ?? '';
    final inputs = asStringMap(nodeData['inputs']) ?? const <String, dynamic>{};
    final title = (layout.title?.trim().isNotEmpty ?? false)
        ? layout.title!.trim()
        : classType;

    final bindings = workflow.bindings;
    final badges = <(String, AppBadgeVariant)>[
      if (bindings.positivePrompt?.nodeId == nodeId)
        (l10n.comfyCanvasSlotPositive, AppBadgeVariant.primary),
      if (bindings.negativePrompt?.nodeId == nodeId)
        (l10n.comfyCanvasSlotNegative, AppBadgeVariant.warning),
      if (bindings.resolutionNodeId == nodeId)
        (l10n.comfyCanvasSlotResolution, AppBadgeVariant.neutral),
      if (bindings.samplerNodeId == nodeId)
        (l10n.comfyCanvasSlotSampler, AppBadgeVariant.primary),
      if (isModelComponent)
        (l10n.comfyCanvasSlotModel, AppBadgeVariant.success),
      if (isExecuting)
        (
          executingMaxSteps > 0
              ? '${l10n.comfyCanvasRunningBadge} $executingStep/$executingMaxSteps'
              : l10n.comfyCanvasRunningBadge,
          AppBadgeVariant.primary,
        )
      else if (isError)
        (l10n.comfyCanvasErrorBadge, AppBadgeVariant.error)
      else if (isCached)
        (l10n.comfyCanvasCachedBadge, AppBadgeVariant.success),
    ];

    final previewEntries = <(String, String)>[];
    for (final entry in inputs.entries) {
      if (_isLinkInput(entry.value)) continue;
      final compositeKey = '$nodeId::${entry.key}';
      final effective =
          (workflow.modelOverrides[compositeKey]?.isNotEmpty ?? false)
          ? workflow.modelOverrides[compositeKey]
          : (workflow.scalarOverrides.containsKey(compositeKey)
                ? workflow.scalarOverrides[compositeKey]
                : entry.value);
      previewEntries.add((entry.key, effective?.toString() ?? ''));
      if (previewEntries.length >= 4) break;
    }

    final borderColor = isError
        ? colors.error
        : isExecuting
        ? colors.primary
        : isSelected
        ? colors.primary
        : isCached
        ? colors.success.withValues(alpha: AppOpacity.mutedHoverStrong)
        : colors.borderDefault;
    final borderWidth = (isError || isExecuting || isSelected) ? 2.0 : 1.0;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppMotion.resolveDuration(context, AppMotionDurations.quick),
        curve: AppMotionCurves.smoothOut,
        decoration: BoxDecoration(
          color: colors.cardBackground,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: borderColor, width: borderWidth),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.smMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '#$nodeId',
                    style: AppTheme.monoStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: colors.textMuted,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xsSm),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              if (badges.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xsSm),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    for (final (label, variant) in badges)
                      AppBadge(
                        label: label,
                        shape: AppBadgeShape.rounded,
                        variant: variant,
                        fontSize: 10,
                      ),
                  ],
                ),
              ],
              if (isExecuting && executingMaxSteps > 0) ...[
                const SizedBox(height: AppSpacing.xsSm),
                AppProgressBar(
                  value: (executingStep / executingMaxSteps).clamp(0.0, 1.0),
                  color: colors.primary,
                  height: 4,
                ),
              ],
              if (previewEntries.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xsSm),
                Divider(height: 1, color: colors.borderSubtle),
                const SizedBox(height: AppSpacing.xs),
                for (final (field, val) in previewEntries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                    child: Row(
                      children: [
                        Text(
                          '$field: ',
                          style: AppTheme.monoStyle(
                            fontSize: 10.5,
                            color: colors.textMuted,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            val,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.monoStyle(
                              fontSize: 10.5,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ComfyWorkflowEdgesPainter extends CustomPainter {
  final Map<String, ComfyUiNodeLayout> layouts;
  final List<ComfyUiGraphEdge> edges;
  final String? selectedNodeId;
  final String? executingNodeId;
  final Color defaultColor;
  final Color activeColor;

  const _ComfyWorkflowEdgesPainter({
    required this.layouts,
    required this.edges,
    required this.selectedNodeId,
    required this.executingNodeId,
    required this.defaultColor,
    required this.activeColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final normalPaint = Paint()
      ..color = defaultColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;

    final highlightPaint = Paint()
      ..color = activeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;

    for (final edge in edges) {
      final from = layouts[edge.fromNodeId];
      final to = layouts[edge.toNodeId];
      if (from == null || to == null) continue;

      final startY = (from.y + 36.0 + edge.fromOutputIndex * 18.0).clamp(
        from.y + 20.0,
        from.y + from.height - 16.0,
      );
      final endY = to.y + math.min(48.0, to.height * 0.45);
      final p0 = Offset(from.x + from.width, startY);
      final p3 = Offset(to.x, endY);
      final dx = math.max(48.0, (p3.dx - p0.dx).abs() * 0.45);
      final path = Path()
        ..moveTo(p0.dx, p0.dy)
        ..cubicTo(p0.dx + dx, p0.dy, p3.dx - dx, p3.dy, p3.dx, p3.dy);

      final isHighlighted =
          (selectedNodeId != null &&
              (edge.fromNodeId == selectedNodeId ||
                  edge.toNodeId == selectedNodeId)) ||
          (executingNodeId != null &&
              (edge.fromNodeId == executingNodeId ||
                  edge.toNodeId == executingNodeId));
      canvas.drawPath(path, isHighlighted ? highlightPaint : normalPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ComfyWorkflowEdgesPainter oldDelegate) =>
      oldDelegate.layouts != layouts ||
      oldDelegate.edges != edges ||
      oldDelegate.selectedNodeId != selectedNodeId ||
      oldDelegate.executingNodeId != executingNodeId ||
      oldDelegate.defaultColor != defaultColor ||
      oldDelegate.activeColor != activeColor;
}
