/// ComfyUI 工作流模板与 LoRA 组合持久化服务。
///
/// 独立落盘至应用支持目录下的 `comfyui_workflows.json`（原子写入 + 串行写锁），
/// 避免大体积节点图 JSON 膨胀 SharedPreferences。
library;

import 'dart:convert';
import 'dart:io';

import 'package:novelai_harness/core/diagnostics/diagnostic_logger.dart';
import 'package:novelai_harness/core/utils/json_read_helpers.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/data/services/atomic_file_writer.dart';
import 'package:novelai_harness/data/services/novelai_service.dart'
    show AsyncLock;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// ComfyUI 工作流与 LoRA 组合存储服务
class ComfyUiWorkflowStore {
  static const String kStoreFileName = 'comfyui_workflows.json';

  final Future<Directory> Function() _directoryProvider;
  final AsyncLock _writeLock = AsyncLock();

  ComfyUiWorkflowStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  Future<File> _resolveFile() async {
    final dir = await _directoryProvider();
    return File(p.join(dir.path, kStoreFileName));
  }

  /// 读取持久化快照；文件不存在或损坏时安全回退空快照并记录日志。
  Future<ComfyUiWorkflowStoreData> load() async {
    try {
      final file = await _resolveFile();
      if (!file.existsSync()) return ComfyUiWorkflowStoreData.empty;
      final rawText = await file.readAsString();
      if (rawText.trim().isEmpty) return ComfyUiWorkflowStoreData.empty;
      final decoded = asStringMap(jsonDecode(rawText));
      if (decoded == null) return ComfyUiWorkflowStoreData.empty;
      return ComfyUiWorkflowStoreData.fromJson(decoded);
    } catch (error, stackTrace) {
      DiagnosticLogger.logError(
        scope: 'ComfyUiWorkflowStore',
        operation: 'load',
        error: error,
        stackTrace: stackTrace,
      );
      return ComfyUiWorkflowStoreData.empty;
    }
  }

  /// 串行原子写入最新快照。
  Future<void> save(ComfyUiWorkflowStoreData data) =>
      _writeLock.runExclusive(() async {
        try {
          final file = await _resolveFile();
          final encoded = jsonEncode(data.toJson());
          await AtomicFileWriter.writeString(file, encoded);
        } catch (error, stackTrace) {
          DiagnosticLogger.logError(
            scope: 'ComfyUiWorkflowStore',
            operation: 'save',
            error: error,
            stackTrace: stackTrace,
          );
        }
      });
}
